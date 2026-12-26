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

Mono is only for commands, paths and output. The brief asks for mono 11.5; Dynamic Type has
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
