# Changelog

Each app has its own version. Every update bumps it, and CI refuses to publish a version that
was already released.

- **iOS:** version in `ios/VERSION`. The build number is the CI run number, so Settings shows
  e.g. `1.1.0 (57)`. Releases are tagged `ios-v<version>`; `latest` always points at the newest.
- **Windows:** version in `windows/src-tauri/tauri.conf.json`, shown on the lock screen and in the
  sidebar. Tagged `windows-v<version>`.

Versions are `MAJOR.MINOR.PATCH`: patch for fixes, minor for features, major for breaking changes.

## iOS 1.11.0 (2026-12-31)
- New: **Mission opens on Today.** A short focus list of what is due now, then this week and later, instead of one long list. The top line says how much is due, how many decisions wait and how many agents are working.
- New: **every to-do says who it is for.** "Agent can take this", or "Only you" with what is in the way: a video, a referee, a sign-in, a payment, a test, your own words.
- New: **Hand to agent.** One tap starts a chat in the right folder with everything Mission knows about the item, and the row then shows that chat working or finished. A track has the same button to continue its next step.
- New: **Decisions.** Everything a session recorded as waiting on you is one list. Answer with Yes, No or a line of text; the answer goes to an agent that records it and carries on.
- New: **Agenda, What moved and Pace** on the Mission home: the next three weeks by day, the last 48 hours of work and submissions, and how the application and job campaigns are going against their goals.
- New: **search Mission**: to-dos, decisions, tracks, applications, jobs, papers and notes in one field.
- New: **Subscribe in Calendar** puts deadlines and track milestones in your phone's calendar.
- New: **Mission is rebuilt around your work.** Projects are research and development only, sorted into Research, Publications and Ventures. Each shows whether it is moving, drifting or waiting on you, and the evidence for that.
- New: **Notebook.** Notebooks with sections, quick notes, checklists, pinning, search and a 30-day trash. Notes save by themselves, work offline, and ask before replacing text changed on another device.
- New: **ask your notebook.** Add PDFs, Word files, web pages or pasted text, then ask a question. Each answer links to the passages it used. Summaries cover a source or a whole notebook.
- New: **Applications** shows the whole pipeline: campaign progress, deadlines, weekly pace and results.
- New: **Jobs** brings together job applications, the career ladder, skills to learn and freelancing.
- New: **Graph** links projects, papers, applications and notes. Draw your own links, turn down suggested ones, or read the same thing as a list.
- Change: **to-dos are researched before they appear.** Each says why it matters and what to do next. The rest wait under Held back with the reason.
- Change: disk space and other box details are gone from Mission; they live in Box.

## Windows 2.6.0 (2026-12-31)
- New: the same Mission and Notebook as iOS 1.11.0: Today, who each to-do is for, Hand to agent, Decisions, Agenda, What moved, Pace, search and the calendar address.

## Server (helmd) 2026-12-31, Mission
- New: `GET /mission/plan` (Today in one call), `GET /mission/search`, and a calendar feed with its own key at `/mission/calendar.ics`.
- New: `POST /mission/attention/{id}/start` and `/answer`, and `POST /mission/tracks/{id}/start`, open an agent chat for a to-do, a decision or a track and remember it. One chat per row; nothing starts when `state.json` is damaged or the agent does not take the first message.
- New: each to-do carries `who`, `blocker` and `chat`. Asks that sessions leave in work state (`needs_user`, `open_owner_decisions`, `pending_decisions`, `open_questions`) become one decision row each.
- Change: the Mission build takes about 11 seconds, down from about 35.
- Fix: Stop reaches a `!command` that is still starting and an agent that has stopped reading; a busy link to the PC no longer shows it as offline.

## Server (helmd) 2026-12-27, Mission and Notebook
- New: Mission data version 3 with tracks, evidence, pipeline, careers and a graph. What counts as a project is set in `~/.helm/mission/tracks.json`.
- New: `helm-mission-vet.timer` researches to-do candidates every 6 hours. Only a cleaned title, organiser and link leave the box.
- New: `/notebook` routes, stored in one SQLite file with full-text search. See `PROTOCOL.md`.
- Change: chat themes and paper titles are read from `~/.helm/mission/tags.json`, no longer from the repo.

## iOS 1.10.0 (2026-12-27)
- New: **redesigned app.** Standard tab bar and navigation, a calmer chat thread with one activity card per turn, a rebuilt composer, and new Chats, Mission, Box, Files and Drop pages.
- New: **the new-chat page starts with your message.** Pick an agent, a model and a folder, then send. Permission and profile settings are gone from the app.
- New: agents are **Claude Code, Claude Code PC, DS and khermes**. Chats made with older agents still open.
- New: **pick the model** when you start a chat and change it at any time from the chat's header. The list comes from the server: Opus 5.6, Fable 5.2, Sonnet 5.6 and Haiku 5.5 for Claude, V4 Flash and V4 Pro for DS.
- New: **every chat shows its model, 5-hour usage and weekly usage** above the message field. Tap for the reset time and what this chat used. DS shows its balance, khermes its GPU hours.
- New: **commands menu.** Every slash command the agent supports is a tap away, with its description. Typing `/` filters the same list.
- Fix: **slash commands other than /clear work.** Their output appears in the chat.
- New: pin, archive, duplicate and permanently delete chats. Messages that were not confirmed survive closing the app and are never sent twice.
- Fix: the turn timer no longer counts from the previous turn after a reconnect.
- Fix: the thread no longer goes blank after sending with the keyboard open, and the Chats title no longer stays on top of the rows.

## Windows 2.5.1 (2026-12-31)
- New: the chat header shows 5-hour usage next to weekly usage.

## Windows 2.5.0 (2026-12-27)
- New: the same new-chat page, four agents, model switching, commands menu and usage display as iOS 1.10.0.
- Change: permission and profile settings are gone. The chat header fits narrow windows.

## Server (helmd) 2026-12-31
- Fix: Claude usage also follows terminal sessions on the box, so it no longer reads 0% after a reset until the next Helm chat. The PC shows the same numbers when it is on the same account.

## Server (helmd) 2026-12-27
- New: `catalog.py` serves each agent's models, commands and usage. New `GET /usage`, and `PATCH /sessions/{id}` takes `model`.
- New: Claude chats switch model without a restart, and Stop no longer ends the agent process.
- Fix: slash command output reaches the apps, and `/clear` updates the saved conversation so a resumed chat starts clean.
- Fix: a chat with queued messages no longer shows as idle between them, and stopping a khermes chat while its GPU starts no longer blocks the messages after it.
- Fix: Stop also works in the moment before a message, a picture or a `!command` has reached the agent.
- Fix: a khermes GPU that does not start leaves the chat usable and says why. An idle khermes chat releases its GPU after 12 minutes.

## Server (helmd) 2026-12-17
- Mission: **stale items clear themselves.** Open opportunities whose deadline has passed and Needs-you to-dos whose due date has gone are removed from Mission at build time and again at serve time, so they disappear at midnight rather than at the next rebuild. Submitted and closed items stay (they still wait on an outcome). The "N deadlines passed more than two weeks ago" row is gone; data.json records the cleared counts under `cleared`.

## iOS 1.9.1 (2026-12-11)
- Fix: **scrolling up through a chat's history works again.** Paging back could fetch the same page forever, so the chat stopped at the newest messages. Older history now keeps loading as you scroll up (each load adds at least a screenful) and reaches the first message.
- Fix: a reply split across two history pages no longer loses its beginning or repeats a fragment.
- Server (helmd): history pages skip streaming fragments that a finished message already covers, so each page carries about three times as many messages.

## Windows 2.4.1 (2026-12-11)
- Fix: a reply split across two history pages no longer repeats a fragment where the pages meet; older history pages are fuller (same helmd change as iOS 1.9.1).

## iOS 1.9.0 (2026-12-10)
- Fix: **Helm no longer hangs when you open a long chat.** Opening a chat used to decode and replay its whole saved history on the main thread (1.6 MB on one chat), and while streaming it re-saved everything every 1.5 s. Chats now open with the newest 150 events and load older ones as you scroll up. The phone keeps the last 300 events per chat and saves in the background every 10 s at most.
- Fix: streaming no longer redraws the whole chat per token. Only the live message redraws, and the scroll tracker, list poll and session merges no longer rebuild every row.
- New: **live status card**: a tilting glass 3D orb with the current tool playing inside it, a phrase from the actual activity ("Reading build.py", "Running tests") or playful ones while it thinks, a timer and the step count. It settles into "Done" with a haptic.
- New: text **streams in smoothly**, words fading in behind a glowing lime cursor. Code blocks shimmer while being written, then get syntax colouring. Tool calls are glass chips (running shimmer, check, red on failure), and "Show all" fetches very long output in full.
- New: the **chat list is grouped by date** (Today, Yesterday, Previous 7 days, Earlier this month, by month), with the time, category, project and harness on each row and a live dot on running chats. Filter by category and search by title or project.
- New: chats **title themselves** a few seconds after the first message, and the title fades in. Renaming is never overwritten. New Chat info sheet: start date and time, last activity, project, harness and model; change the category there. Each chat shows "Started …" above its first message.
- Change: new output is followed only when you're at the bottom; otherwise a "New output" pill appears. Reconnects resume quietly.
- Fix: a failed, unsent message could vanish when another device sent one; older-history pages could duplicate a split message; returning from background reconnected chats left open on other tabs; a late ping could revive a stopped stream.

## Windows 2.4.0 (2026-12-10)
- New: **Mission** view (Ctrl+7, under Chats). The box-wide dashboard now lives inside Helm, with a red badge counting urgent items. Needs you (Done, Snooze, Undo, Restore all), box health, grant, job and campaign funnels, projects (New chat here, Open folder), opportunities, research and an interactive project graph. Links open in the browser.
- New: **chats open at the latest message almost at once**, and older history loads as you scroll up without the view jumping. Huge tool outputs are trimmed, with a "Show all" button. Chats used to replay their whole history from the first event on open.
- New: **live status card** while the agent works: a 3D glass orb, a phrase from the actual activity ("Reading build.py", "Running tests"), 34 idle phrases, elapsed time and the step count.
- New: replies **stream in smoothly** word by word with a glowing caret, and code blocks light up when finished. Tool calls are compact glass chips that show running, done or failed and expand on click. A "↓ New output" pill appears when you're scrolled up, and dropped connections resume silently.
- New: the **chat list is grouped by date** (Today, Yesterday, Previous 7 days, by month) or by project, with category filter chips and search. Each row shows the category, project, harness and time. The header shows when the chat was started and last active. Chats **name themselves** after the first message, and you can change the category from the header.
- Fix: a list poll could flip a finished chat back to "running", leaving Stop stuck. Resume, Rename and Retry could act on whichever chat was open instead of the one that asked. A turn ended by an interrupt could stay "streaming" forever. A late delta could duplicate text. Tool results whose call sat on an older page showed as an anonymous "tool".
- Fix: rows replayed their entrance animation on every re-render; the reconnect banner restarted its spinner every tick; sent messages flickered; the list rebuilt every 5 s even when unchanged, swallowing clicks; in the light theme, code blocks had a grey box on every line.
- Motion respects Windows' reduce-motion setting and pauses while Helm is hidden.

## iOS 1.8.1 (2026-12-10)
- Fix: **Back works again in Drop's folders.** The "Box folder" and "On this iPhone" links in Drop's folder menu were links inside a menu, which SwiftUI pushes unreliably. Those screens could open without a working Back button or swipe. They now open the standard way.
- Fix: **no more More tab.** With Mission added there were six tabs, so iOS put PC and Files under More. That wrapped them in a second navigation layer and broke Back inside them. Box and PC now share one tab with a **Box | PC** switch (it remembers your choice), so the bar holds Chats, Mission, Drop, Box and Files.

## iOS 1.8.0 (2026-12-10)
- New: **Mission** tab (second, after Chats). The box-wide dashboard now lives inside Helm, and the tab badge counts urgent items. With six tabs, PC and Files move under More.
- New: **Needs you** queue grouped by urgency. Swipe to mark Done or Snooze (1 day / 1 week, more in the long-press menu), with Undo and "Restore all".
- Tap through from any item: box alerts open the Box tab, tasks show their full instructions, and "waiting" counts open the matching opportunities.
- Box health at a glance (disk, memory, load, failed services), plus grant, job and campaign funnels with progress toward the 500-application goal.
- **Projects** grouped by theme, with search, live service/tmux/container markers and 30-day activity. **New chat here** starts a chat in the project folder, and **Open folder** opens it in the file browser.
- **Opportunities** by stage and source, sorted by deadline with days-left colouring. Links open in Safari, and application folders open in the file browser.
- **Research**: papers by stage and dossiers by category.
- Opens instantly offline from the last download; pull down to rebuild the dashboard on the box.

## helmd (2026-12-10)
- New: **Mission**, the box-wide dashboard that used to be the standalone mission-control page on :3390, now part of Helm. `server/mission/build.py` scans projects, grants, jobfinder, the 500-application job campaign, papers, dossiers and box health every 15 minutes (`helm-mission-build.timer`). helmd serves the result at `GET /mission/summary`, `GET /mission`, `GET /mission/graph` and `POST /mission/refresh`. See PROTOCOL.md.
- New: a **Needs you** queue ranks box alerts, near or missed deadlines, interview and to-do tasks, and items waiting on you. Long tails collapse into one row each. `POST /mission/attention/{id}/dismiss|snooze|restore` keeps per-item dismissals and snoozes across rebuilds.
- New sources: campaign-500 applications (deduped as in `tools/count.py`) and its needs-you task list; failed systemd units in box health.
- Faster: one git call per repo, run in parallel, cuts the project scan from 33 s to about 3 s. A full rebuild takes about 37 s, down from 62 s.
- The old `mission-control.service` and its timer are disabled. The standalone HTML page is gone; the Helm apps render Mission natively.
- New: **auto-titles and categories for chats.** After the first message, helmd writes a 3-6 word title (Groq gpt-oss-20b, about 1 s; a cleaned first line if that fails) and a category: the Mission theme of the project folder, or one the model picks. Older chats are backfilled at startup. A chat you rename keeps your title. `PATCH /sessions/{id}` also takes `category`.
- Faster: `GET /sessions` drops the per-chat slash-command lists (310 KB to 46 KB for 126 chats).
- Faster: `GET /sessions/{id}/events?tail=N&compact=1` opens a chat at the bottom with only recent events, merges streaming deltas and trims huge tool outputs (700 KB to 120 KB on a long chat). `GET /sessions/{id}/events/{seq}` fetches one full event on demand.
- Smoother streaming: the WebSocket merges token deltas from the same poll window into one frame and polls every 0.1 s while output is flowing.

## Windows 2.3.0 (2026-12-09)
- New: **paste files and screenshots** with Ctrl+V. They go to Drop, to the open Files folder, or to the open chat as attachments, depending on the view. Text pastes as before. Pasted screenshots are named `pasted-<time>.png`.
- New: Drop has **Send files** and **Send folder** buttons in its header. Folders sent to Drop now work (they used to fail with "not a file") and show as from PC.
- New: sends in Drop appear under **Sending** with a progress bar and Cancel. A failed send stays under **Not sent** with Retry and Dismiss. Failed uploads in the transfers tray have Retry too.
- New: loading skeletons, empty states with upload buttons, and error states with Try again in Drop and Files. A slow folder keeps the old list dimmed until the new one arrives.
- Change: the drag hint is a card that says where dropped files will go.
- Change: Drop thumbnails load as they scroll into view and are shrunk once, so opening a Drop full of photos is much faster (30.6 s to 3.1 s in testing).
- Fix: stray "nullnullnull" text in the Files folder-upload card, and the same bug in the PC, Box and sidebar views.
- Fix: the Files table drew a heavy black focus frame; the selected row now shows a lime bar.
- Fix: in the light theme, toasts drew dark text on a dark pill.
- Fix: the transfers tray covered the send button in chat and Drop.

## helmd (2026-12-09)
- `POST /drop/send` takes an optional `sender` (`box` by default, or `pc`), so folders the Windows app sends to Drop are labelled PC.

## iOS 1.7.0 (2026-12-09)
- Fix: **choosing files to upload works again.** Tapping Files in Drop, in a chat's attach menu, in Files (box and PC) or in Upload to box often did nothing. Helm attached a SwiftUI file importer in six views, and with several alive at once in the tab bar SwiftUI silently stopped presenting them. Every one now opens the same native Files picker, presented directly. Picked files arrive as copies, so iCloud files are downloaded first and nothing depends on the picker's access window. Folders are still picked in place.
- Fix: importing a .p12 certificate in Settings uses the same picker.
- New: **Paste** in Drop's + menu. An image on the clipboard is sent as a JPEG, and text goes into the note field.
- New: **drag and drop into Drop.** Drag photos or files in from another app (iPad split view, or across apps on iPhone) and they are sent to the box. The thread shows a dashed target while you hover.
- New: Drop shows **day separators** (Today, Yesterday, then the date), and each bubble shows just the time.
- New: uploads in Drop show **bytes sent, total and percent** instead of just "Sending…".
- Change: Drop's error banner wraps long messages and dismisses with a tap.

## Windows 2.2.0 (2026-12-04)
- New: a **navigation pane** in the Windows 11 style, with icons and labels for every view. Ctrl+B or the menu button collapses it to icons, and Helm remembers the choice. Below 1100px wide it collapses on its own.
- New: a **status bar** along the bottom showing the connection, whether the PC is online (with its latency), transfers in progress, the current view and the app version.
- New: **right-click menus** on files (box and PC), Drop items, sessions, and processes on the box and the PC. Shift+F10 or the menu key opens the same menu from the keyboard.
- New: **sortable tables**. Click a column header in Files, PC files, or the Box and PC process lists to sort, and click again to reverse.
- Change: **Drop** is now master-detail. The list sits on the left, and the selected item opens on the right with a preview, its details and its actions.
- Change: the whole app follows **Fluent** styling: Segoe UI Variable, 30px controls, smaller corner radii, 1px borders, a Mica-like background, clear hover, pressed and focus states, and 150 to 250ms motion that turns off under reduced motion. Dark is the default, light is kept, and the lime accent is used more sparingly.
- Change: every view has a command bar along the top, chats read at 760 to 900px wide, icons come from a single SVG set, and empty views show a short hint.
- Change: the **PC overview** shows processor and memory as ring gauges.
- Fix: the name column in Files no longer pushes its row borders out of line with the other columns.
- Fix: coming back to a chat, from another view or by picking the same session again, always shows the latest output instead of jumping to the top.

## Windows 2.1.0 (2026-12-04)
- New: a **PC** view on the rail (Ctrl+6) for the Windows PC that helmd reaches over the reverse tunnel. Overview shows online state, latency, the PC's Claude Code version, CPU, memory, disks and battery, and offers Restart, Shut down and Sleep (each confirmed) plus Cancel shutdown. Files browses every drive with download (folders as .zip), upload of files and folders (also by drag and drop), new folder, delete to the Recycle Bin, Send to Drop and "Claude here". PowerShell runs commands in a chosen folder. Processes sorts by CPU, memory or start time, searches, and ends a process after a confirm. An offline PC shows one clear "PC offline" card, and nothing polls faster than every 15 seconds.
- New: Claude sessions on the PC. Pick the **Claude Code · PC** harness in the new-session composer and the folder switches to the PC home, the browser lists Windows folders, and switching back to a box harness restores the box folder. If the PC is offline, its note is shown. PC sessions carry a PC badge in the session list and the chat header. "New Claude session on PC" opens the composer with the PC harness already chosen.
- New: **Send to PC** on box files in Files, and **Save to PC** on Drop items. The toast shows where the file landed.
- Change: Drop items sent from this app are labelled PC and drawn apart from Box and Phone items, since uploads and notes now go out as `sender: pc`.
- Fix: dropping files onto the Files view uploaded them twice.

## Windows 2.0.1 (2026-12-03)
- Change: builds sealed with `tools/seal.py --no-password` open straight into the app, with no lock screen, no 30-minute idle lock, and Lock doing nothing. Password-sealed builds behave as before.

## Windows 2.0.0 (2026-11-29)
- New: **Drop**, the same thread as the phone. Send files and notes, see and save what `helm-send` delivers, with an unread badge on the rail. Drop files onto the window to send them.
- New: **Box** is a controller. It has a dashboard with CPU, memory, load and disk rings, a 15m or 1h history chart and an Attention strip. Containers are grouped by compose project, with actions and searchable, followable logs. Services have actions and the unit journal. Processes take signals. Network shows WireGuard peers, interfaces and ports. Cron schedules are in plain English. Quick actions can be edited. The first container scan can take about two minutes, and a loading state shows while it runs.
- New: tool calls play as animated scenes per kind of step, with a rotating caption and a step trail. Finished runs fold to one line (e.g. "7 steps · 1 failed") and expand on click. **Settings → Show raw tool output** brings back per-call cards.
- New: a project sidebar. Sessions are grouped by folder, the groups collapse, each session has a status dot, and the list is searchable. New sessions start from a composer: pick the folder, harness and model, then type the first message.
- New: tool blocks collapse. Edit, MultiEdit and Write show red/green diffs, Bash shows the command with collapsible output, and TodoWrite shows a plan panel.
- New: a resizable side panel (Ctrl+\) with Changes (files the session touched, plus a git diff when available), Preview (any file, highlighted) and Terminal (the session's tmux pane).
- New: a command palette (Ctrl+K), full keyboard control, a shortcuts list (Ctrl+/) and a usage meter in the chat header.
- Design: rebuilt as ES modules with no framework or bundler. The look is calm, dense and dark-first, with a light theme. Animations respect the reduced-motion setting.
- Fix: a hidden sidebar or panel no longer collapses the main view, and long session lists no longer stretch the window.
- helmd: new `GET /box/git` (read-only status and diff for a folder, bounded like `/box/*`). The panel falls back to the shell when the server is older.

## iOS 1.6.0 (2026-12-04)
- New: a **PC** tab for the Windows PC, which is reached through the box's reverse tunnel. It shows whether the PC is online, the tunnel latency, the PC's Claude Code version and uptime, plus CPU, memory and battery rings, disks and GPUs. It polls every 20 s (system info every 60 s) and shows a clear offline state when the PC can't be reached.
- New: **PowerShell** on the PC, in the same console as the box shell. **Processes** can be sorted by CPU, memory or start time and searched, and you can kill one after a confirm.
- New: **Power**. Restart, shut down or sleep the PC, each with a confirm step. Cancel shutdown aborts a pending restart or shutdown.
- New: **PC files**. Browse drives and folders, download files (folders come as a .zip) to Files or the share sheet, and upload files, folders, photos or videos from the phone. You can also make folders, delete to the Recycle Bin after a confirm, and send any file or folder to Drop.
- New: **New Claude session on PC** starts a chat whose agent runs on the PC. In the composer, choosing the PC harness sets its default folder, the folder picker browses Windows paths (`C:/...`), and an unavailable harness shows why. PC sessions carry a PC badge in the list.
- helmd (server 2026-12-04): the `pc` harness runs Claude Code on the PC, `/pc/*` adds PC status, system, PowerShell, processes, power, files and transfers, Drop items can come `from: pc`, and `/dirs` lists Windows folders, with hidden folders flagged. See PROTOCOL.md "PC controller".
- New: Drop labels items sent from the PC and downloads them like box items. Files in Drop have a **Save to PC** action that lands them in the PC's Downloads › Helm and shows the path.

## iOS 1.5.0 (2026-11-28)
- New: while an agent works, its tool calls play as an animated scene instead of raw shell output. Each kind of step has its own loop: a scrolling terminal for shell commands, turning pages for reads, a scribbling pencil for edits, a sweeping lens for searches, a spinning globe for web fetches, orbiting helpers for subagents, and ticking boxes for to-do lists. A rotating caption and a trail of step icons go with it.
- New: when the steps finish, the run folds to one line (e.g. "7 steps", or "7 steps · 1 failed"). Tap it to see the commands and their output.
- New: **Settings → Chat → Show raw tool output** brings back the old per-call cards. Reduce Motion shows a still icon instead of the animation.

## iOS 1.4.0 (2026-11-26)
- New: the **Box** tab is now a live controller dashboard. It shows CPU, memory, load and disk rings, and a 15m or 1h history chart for CPU, memory, swap, load, network or disk I/O.
- New: an **Attention** strip lists failed units, unhealthy or restarting containers, full disks, hung mounts, and memory, swap or load pressure. Tap an alert to open its logs or the right screen.
- New: **Containers**. Every Docker container, grouped by compose project, with filters (running, stopped, trouble) and start, stop, restart and kill. Logs can be searched, followed and shared.
- New: **Services**. Every systemd unit, failed first, with start, stop and restart, the unit journal, and an errors-only view.
- New: **Processes**. A live top-style table sorted by CPU, memory or age, with search. Swipe to TERM or KILL; tap for HUP, INT and STOP/CONT.
- New: **Network** (WireGuard peers, interfaces, listening ports) and **Cron** (crontab with schedules in plain English).
- New: **Quick actions**. One-tap saved commands with an optional confirm step. You can edit, reorder and add them, and their output opens in a sheet.
- Improved: storage shows every mount and flags ones that are not responding. There is also a 1-hour journal errors view, and you can pull to refresh everywhere.

## iOS 1.3.0 (2026-11-17)
- New: **Drop** tab, a Telegram-style thread between the phone and the box. Send photos, videos,
  files and notes with +; a typed note rides along as the caption of the files you attach.
  Everything sent lands in one folder on the box, `/root/drop`.
- New: the box can send to the phone. `helm-send <file|folder> [-c caption]` or `helm-send -m "note"`
  puts it in the thread (a snapshot goes to `/root/drop/to-phone/`). Tap a file to download and
  preview it; small files arriving while Drop is open download automatically. Folders come as .zip.
- New: unread badge on the Drop tab for things the box sent (polled while the app is open).
- New: on the phone, everything sent or received through Drop is kept in
  Files › On My iPhone › Helm › Drop. The folder button in Drop opens either side.
- Changed: sharing a file into Helm asks "Send to Drop" or "Upload to a box folder".
- Files tab: Drop shortcut to `/root/drop`.

## Windows 1.2.0 (2026-11-12)
- New: switch model mid-chat. The model chip in the chat header opens a searchable picker, and
  `/model` (bare) does the same; `/model <name>` switches directly on any harness. Claude switches
  in place; other long-lived harnesses restart their runner; per-turn harnesses apply it next message.
- New: New chat uses the same searchable model picker (Default shows the harness default).
- New: slash menu shows a description for each command, ranks prefix matches first, and lists
  models after `/model `. Tab completes, Esc closes.
- New: transfers tray (bottom right) for uploads and downloads with progress, rate, ETA and Cancel.
  Attachment chips show a progress ring; a failed attachment can be retried.
- New: Files has breadcrumbs, folders-first natural sorting, file-type icons, relative times, an
  empty-folder state, and double-click to download.
- Design: refreshed UI: layered surfaces, floating composer card, icon nav, glass modals and menus.
- Fix: a slow folder listing could overwrite a newer one, so an upload could land in the previous
  folder.

## helmd (2026-11-12, model switch)
- New: `PATCH /sessions/{id}` accepts `model` (see PROTOCOL.md). `/model X` sent to a Claude chat
  is now recorded in the session's `model`.

## Windows 1.1.0 (2026-11-12)
- New: when helmd restarts a dead runner to take your message, the chat shows "Reconnecting to
  <harness>…" until it is idle or running, and the message waits as "Reconnecting…" instead of failing.
- New: Box has GPU burst (warm, release, status) and Auto-kill (reaper settings, "Kill stale now") tabs.
- New: Upload folder in Files (or drop a folder): uploads recursively into a new folder, with n/total
  progress and per-file errors. Empty subfolders are recreated.
- New: confirm before stopping a service, restarting helmd/caddy/WireGuard, or running a destructive
  shell command (rm, kill, reboot, systemctl stop, …).
- CI: `build-windows.yml` builds NSIS and MSI installers as artifacts (unsealed: no credentials in CI).

## iOS 1.2.0 (2026-11-12)
- New: when helmd restarts a dead runner to take your message, the chat shows "Reconnecting to
  <harness>…" (amber) instead of "Working", and the message stays "Sending…" rather than failing.
- New: a failed attachment upload is no longer silently dropped. Its chip turns red; tap it to
  retry or remove it. Sending is blocked, with a short explanation, while any upload has failed.

## iOS 1.1.1 (2026-11-12)
- Fix: a message sent from another device no longer removes your own in-flight message.
- Fix: Retry resends the failed message as-is instead of overwriting your draft.
- Fix: the Stop button and typing indicator no longer vanish for a few seconds mid-reply.
- Fix: a send that took a while (runner being revived) is no longer falsely marked failed.

## Windows 1.0.1 (2026-11-12)
- Fix: markdown links containing brackets or bold no longer produce broken markup.
- Fix: double-clicking Start no longer creates two chats; locking closes open dialogs.
- Fix: Delete really deletes (with a "Stop only" option) instead of the chat coming back.
- Fix: a typed slash command sends on one Enter; reconnect backoff resets on idle chats.
- Fix: uploads stream from disk, folders get a clear error, failed downloads leave no .part file.
- Hardening: request paths must start with `/`; streams opened while locking are closed.

## helmd (2026-11-12)
- Fix: a chat whose harness exited no longer 503s forever; it is shown as exited and revived on send.
- Fix: `!cmd` no longer orphans the harness and starts a second one.
- Fix: messages over ~64 KB are delivered instead of silently lost.
- Fix: a missing image attachment no longer crashes the chat.
- Fix: streamed text carries the real message id, so the live bubble is replaced by the final one.
- Fix: the WebSocket tails new bytes off the event loop instead of re-reading the whole log 5x/s.
- Fix: codex messages starting with `-`; tmux send of `-h`/key names; `/box` shell timeouts kill children.
- Hardening: session ids validated; unavailable harnesses rejected; reaper ignores foreign hx-* sessions.

## iOS 1.1.0 (2026-11-12)
- Fix: going back from a chat and tapping a chat could open a different one. The list was
  re-sorting under the tap; it now stays current while a chat is open and settles while going back.
- Fix: new output no longer scrolls you away from what you are reading (chat, tmux, shell).
- Redesigned look: theme, motion, restyled views, brand marks.
- Builds now carry a real version and build number.

## iOS 1.0.0 (2026-11-07 and earlier, unversioned builds)
- Chats with Claude Code, Codex and other harnesses; queueing, interrupt, resume.
- Box remote control (system, tmux, services, shell), Files tab, uploads.
- Public mTLS route with client-certificate import.

## Windows 1.0.0 (unreleased)
- First desktop release: chats, Box, Files, password lock, its own client certificate.
