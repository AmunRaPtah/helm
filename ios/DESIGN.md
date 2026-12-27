# Helm design system

Every UI change in `ios/` follows this file. The Windows app is not covered yet.

Feel: Apple-native, calm, premium. Dark only.

**Source of truth:** `ios/Helm/Theme/HelmTheme.swift`. Views use tokens, never literal
colours, font sizes or radii. If a value is missing, add a token here and there first.

## Colour

| Token | Value | Use |
|---|---|---|
| `bg` | `#0B0C0D` | screen background |
| `surface` | `#141618` | cards, inputs |
| `raised` | `#1D2023` | user bubbles, sheets, controls on a card |
| `well` | `#08090A` | code and command output |
| `line` | `#24272A` | 1px borders and dividers |
| `fill` | white 6% | tracks, tags, icon tiles |
| `textPrimary` | `#ECEDEE` | titles, body |
| `textSecondary` | white 70% | supporting text |
| `muted` | `#8A8F94` | captions, metadata |
| `lime` | `#C6F24E` | see the rule below |
| `onLime` | `#0B0C0D` | ink on lime |
| `success` | `#5BD68A` | finished, connected |
| `warning` | `#F5B544` | reconnecting, degraded |
| `danger` | `#FF5A52` | failed, destructive |

**The lime rule.** Lime means one of three things: something is live or running, this is the
primary action, or this is the current selection. It is never decoration and never a glow.
A live metric (CPU, RAM) counts as live. Finished work is `success`, not lime.

`muted` on `bg` measures 6.0:1 and on `raised` 5.0:1, so it is safe for small text.
Don't go dimmer for anything a person needs to read.

## Type

System font. Every role is a Dynamic Type style, so it scales with the user's setting.

| Role | Size / weight | Token |
|---|---|---|
| Large title | 32 semibold | navigation bar appearance |
| Title | 20 semibold | `HelmFont.title` |
| Headline | 16 semibold | `HelmFont.headline` |
| Body | 15 regular, line height 1.5 for prose | `HelmFont.body` |
| Subhead | 13 medium | `HelmFont.subhead` |
| Caption | 12 regular | `HelmFont.caption` |
| Mono | 12 (11 in dense rows) | `HelmFont.mono()` |

Mono is only for commands, paths, code, output and ticking timers. Labels are system font, sentence
case, without tracking, never all caps. The brief asks for mono 11.5; Dynamic Type has
no such step, so it is 12 with 11 for dense rows.

## Layout

- 4pt grid: `HelmSpace` `xs 4, sm 8, md 12, lg 16, section 20, xl 24, xxl 36`. `xxs 2` is for
  hairline gaps inside one label only.
- Screen padding 16, card padding 16, section gap 20.
- Radii: card and bubble 20 (`card`), bubble tail 6 (`tail`), small elements 10 (`chip`),
  inputs and pills `Capsule()`. Always `.continuous`.
- Hit targets are at least 44x44, even when the glyph is smaller.
- No shadows. Depth is a surface step plus a 1px line.

## Materials

Floating chrome (tab bar, sticky headers, sheets) uses `HelmChrome`: `ultraThinMaterial`
under `bg` at 72%, with a 1px `line` on the top edge. SwiftUI's material sets its own blur
radius and saturation, so the brief's 20-30 blur and 180% saturation are approximated.
Chrome respects the safe areas.

## Exceptions

These may use colours outside the table:

- **Harness brand colours** (`HarnessStyle`): identify an agent, on its badge only.
- **Chat categories** (`HelmColor.Category`): identify a project group.
- **Syntax colours** (`HelmColor.Syntax`) and ANSI colours in command output.

Icon glyphs inside a fixed-size badge scale with the badge, not with Dynamic Type.

## Motion

Tokens and primitives are in `ios/Helm/Theme/HelmMotion.swift`. To see them all, open
Settings and long-press the version number.

| Token | Spring (stiffness / damping) | Use |
|---|---|---|
| `snappy` | 500 / 35 | taps, toggles, button morphs |
| `smooth` | 300 / 30 | cards, layout changes, expand and collapse |
| `gentle` | 180 / 24 | sheets, page transitions |
| `morph` | response 0.28, damping 0.78 | a button or icon turning into another |
| `sheet` | response 0.45, damping 0.9 | content moving inside a sheet |

Timed curves are for plain fades and progress only: `micro` 150ms, `standard` 250ms,
`page` 400ms, all `cubic-bezier(0.2, 0.8, 0.2, 1)`.

| Primitive | How |
|---|---|
| Pressable | `.buttonStyle(.pressable)` on every tappable surface. Scale 0.97, opacity 0.85. `.pressableCard` adds a light haptic, for cards and rows whose action plays none |
| FadeSlideIn | `.transition(HelmMotion.appear)` for inserted items, `.fadeSlideIn()` for first load |
| Collapse | `Collapse(isExpanded:) { ... }` |
| Shimmer | `SkeletonBlock`, `SkeletonRow`, `SkeletonList` |
| Pop | `.transition(HelmMotion.pop)` for badges and checks |
| Haptics | `Haptics.tap` state change, `.send` send or stop, `.rigid` a control snapping into place, `.success` done or copied, `.error` a turn that failed, `.warning` an action that did not go through or before a destructive confirm, `.selection` segmented controls and swipe thresholds |

Rules:

- Animate transform and opacity only. Height is allowed for `Collapse`.
- Use `withHelmAnimation` and `.helmAnimation`. They respect Reduce Motion, which swaps
  movement for a crossfade and stops loops.
- Only the live pulse loops for as long as a state lasts, and it pauses while the app is not active. Shimmer loops too, but only while
  content loads. Nothing else loops.
- Use native buttons and system push and pop, so edge swipe and VoiceOver keep working.

## Shared controls

`ios/Helm/Theme/HelmControls.swift` and `HelmToast.swift`. Use these before writing a new one.

| Control | Use |
|---|---|
| `HelmConfirm` + `.helmConfirm($pending)` | every destructive action (delete, stop, restart, kill). Asks with a system sheet and gives the warning haptic |
| `HelmErrorCard` | a refresh failed but older content is on screen: message and Retry |
| `HelmLoadFailed` | nothing could be loaded: replaces the placeholders, message and Retry |
| `HelmEmptyState(systemImage:)` | loaded, and there is nothing |
| `HelmTag` | a state or fact. System font, not tappable |
| `HelmFilterChip` | a filter in a scrolling row. `lime` text only when selected |
| `HelmSegmented` | two to four choices, sliding indicator |
| `HelmRing`, `HelmBar` | progress. `lime` while moving, `success` when done, else neutral |
| `HelmNavRow`, `HelmIconTile` | a row that opens something. Icons are neutral |
| `HelmToast.success/.error/.info` | the result of an action. Never for something that needs an answer |

- Every list has four states: skeleton, content, empty, error. A skeleton never stays up after
  a failure.
- An action that fails says so. No `try?` on something the user asked for.

## App shell

`ios/Helm/App/TabShell.swift`.

- The system `TabView` bar. On iOS 26 it is the Liquid Glass bar, untouched; older systems get
  the frosted `bg` fill from `HelmAppearance`. Selected tab `lime`, badges `danger`.
- Every root screen has `.helmTabRoot(HelmTab.x)`: tapping the selected tab again scrolls it to
  the top. Changing tab plays `Haptics.selection()`.
- Every pushed screen has `.helmPushed()` where it is pushed, which hides the tab bar.
- Root screens use the large title, which collapses to the small centred one. Pushed screens
  use the system push, so edge swipe back always works. A chat opened from its row zooms out of
  the avatar (iOS 18 and later, not with Reduce Motion).

## Chats list

- Groups in this order: Running, Pinned, Today, Earlier. A chat is in the first one that fits.
  Running is ordered by when the chat was created, so rows don't swap on every step. Archived
  chats sit behind a row at the end; one that starts working shows under Running.
- Row: avatar, title, and under it the last thing said. While running, a live dot and the
  current step instead. On the right a relative time over the project chip. Ended chats are dimmer.
- Swipe left: Stop while running, else Archive; then Delete. Swipe right: Pin. Everything is
  also in the long-press menu. Swipe tints are `raised`; only Delete is `danger`.
- Stop and Delete ask first, with a warning haptic. Delete is permanent and says so.
- Pin, archive and rename show at once and are taken back if the server refuses.
- "New chat" floats bottom right. With no chats, the empty state has the button instead.
- Section headers are semibold subhead, sentence case, `muted` (`HelmSectionHeader`).

## Chat thread

`ios/Helm/Views/Chat/`.

- Header: title on one line, then a `StateDot`, the model and the short folder path.
  The dot is `lime` running, `muted` idle, `danger` after an error.
- Agent text has no bubble and uses `prose` (text at 90%). User bubbles are `raised` with a
  1px `line` border, radius 20 with a 6 tail, at most 80% wide.
- Days are split by a caption between two hairlines. System events in a row become one muted
  line that expands with `Collapse`.
- The thread follows new content only when it is already near the bottom. Otherwise a
  floating pill says "New activity".
- The composer has one round action button: Stop (running, empty), Send (has text), muted
  (idle, empty). It grows to five lines, then scrolls.

## Activity card

`ChatRows.swift` splits the transcript into turns; `ActivityCard.swift` draws one card per turn.

- One card per agent turn, on `surface` with a 1px line, radius 20, padding 16. It sits after
  the turn's last step, so the answer reads below it.
- Header: "Working · step 3 of 5 · 1:05" with the live pulse, "Done · 5 steps · 1:42" with a
  `success` check, "Failed at step 3" with a `danger` dot and Retry (sends the last message
  again), or "Stopped".
- Steps: a 24pt mark on a 1px rail, a plain title (the agent's own description, else
  `StepText`), then the exact command in mono, two lines, tap to expand.
- Only the running step has a highlight and a `lime` title.
- More than five steps: the older finished ones fold into "+ N earlier steps".
- `WaitingCard` is the same surface for "Starting" and "Reconnecting to".

## Output sheet

`OutputSheet.swift`, `ANSIText.swift`.

- Detents 50% and 92%, grabber, background `well`. The app behind scales to 0.94.
- Command and output are selectable, with a copy button each. Output is mono with line
  numbers, scrolls both ways and draws only the visible lines.
- ANSI colours map to our tokens. Output of a failed step is `danger`.
- The footer shows the exit code only when it is known, then the duration.

## Box

The tab opens on one card per machine: icon tile, name, address, a still dot with a word
(Online, Needs attention, Offline, Checking), and thin CPU, memory and disk bars. Bars are
neutral until they pass a warning level. A tap pushes the machine's page. A long press offers
the terminal, the ssh command and, for the PC only, a restart. The server can't be restarted
from Helm.

Machine pages use an inline title with the hostname. `BoxView` and `PCView` start from the
data the cards already hold, so they never open on a skeleton if the card was filled in.

Mission links go through `HelmRouter.machineRequest`, which skips the cards.

## Connection, waiting messages and notices

- **Connection pill** (`ConnectionPill`): hangs 8 under the chat's header. "Reconnecting…" in
  warning with a spinner, tap to try at once; "Connected" in success, gone after 1.5 s. It follows
  `SessionStream.isOffline`, which does not flicker with every attempt.
- **Waiting messages**: a message written without a connection shows a clock and "Pending", with
  Cancel. It is kept on disk and goes out by itself, in order. Only messages that certainly never
  left the phone do this: the server does not filter duplicates, so a timeout or a lost reply
  shows "Not sent" with Retry instead.
- **Notices** (`HelmToast`): results of an action the user cannot see on the screen itself, such as
  "Copied" or a failed pin. Success and error play their own haptic; do not add a second one.
  An agent that finishes while its chat is not open gets an info notice with a way to open it,
  unless the user stopped it.

## Mission

- Mission covers research and development, applications, jobs and how they connect. Software
  products and box health do not belong here; health lives in Box.
- A to-do reaches Needs you only after it has been checked, and always says why it matters and what
  to do next. Everything else waits under Held back with its reason, one tap from being pulled up.
- Status is an icon and a word, never colour alone. Drifting and Waiting on you are the only ones
  that take a colour. Every status states its evidence ("Soak test is 12 days late").
- Count toward a goal with the campaign number, not the all-time total. Weekly bars are one hue.
- Graph: three theme hues checked for colour blindness, plus shape (circle, square, diamond) and a
  label. Rings mark status. Lime is only for links the user drew. The list shows the same nodes and
  is the way in for VoiceOver. The layout is deterministic, so a node stays where it was.
- The tab badge counts urgent items only. A row that opens nothing has no chevron.
- Done and Dismiss can be undone from a bar that sits clear of the tab bar.
- Notebook: a note opens to read when it has text and to write when it is empty. Checkboxes tick in
  either. Saving is silent; the note's status line is the only place that reports it, and a note
  changed elsewhere is never overwritten without asking.
- An answer from Ask carries numbered links to the passages it used. An answer without any says so,
  because it is not backed by the notebook.
