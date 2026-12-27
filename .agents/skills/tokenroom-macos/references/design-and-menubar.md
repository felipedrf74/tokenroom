# Tokenroom macOS — Design Tokens & Menu Bar

## Tokens (single source)

| Token | Value | Role |
|---|---|---|
| Material | `.menu` / `.popover` | Popover chrome |
| Ink | `Color.primary` | Names and figures, until a limit is critical |
| Mute | `Color.secondary` | Captions, timestamps |
| Track | `Color.primary.opacity(0.08)` | Empty meter |
| Fill | level colour, tinted start (`MeterTrack`) | Used-bar and ring |
| Healthy | `#6EC4F5` | 0% used (light blue) |
| Watch | `#F2C416` | ~50% used |
| Tight | `#E87A10` | ~75% used |
| Critical | `#D62D26` | 100% used |
| Stale | secondary at 0.55 opacity | Last-good after a failed refresh |
| Menu type | 12pt semibold tabular % | Menu-bar extra |
| Popover name | system 13 semibold | `Grok` |
| Popover % | system 22 medium, tabular (Classic); see Popover for the other styles | `42%` |
| Caption | system 11 regular, secondary | `Weekly · resets in 3d 4h` |
| Meter | height 8, corner radius 6 | Used fill only |
| Rhythm | 8 pt | Card padding 12, gap 10 |

Memorable element: compact extra — brand glyph + tabular %, or iStat-style vertical used-bars. Names live in the popover. No status dot. Keep it narrow so macOS 27 does not park it behind the overflow chevron.

Colour is data: only a reading carries a usage colour, on its meter or ring and in a short caption about it. Tabs, links, switches, titles, and icons never do; controls use the system accent (blue, not the brand orange, which was also the tight level) and the selected iPhone tab and Watch titles are ink. The design is recorded in `docs/superpowers/specs/2026-11-06-ui-overhaul-design.md`.

`TokenroomTokens.ink(remaining:isStale:)` owns popover percent color: ink until a limit is critical. Menu-bar type uses `Color.primary` only. Menu-bar height measures usage, and its colour is that percentage's level colour (`TokenroomTokens.usageColor`: blue below 50%, yellow, orange from 75%, red from 90%), the same scale on both bars of a pair, gray when stale; the forecast is told in the tooltip and VoiceOver, not by the bar's colour. Popover, iPhone, widget and Watch meters and rings fill in the same level colour, flat apart from a slightly lighter tint where they start (`MeterTrack`); no sheen, tip bead, or shadow. The pace mark is 1.5 pt `paceMark` (primary 0.5) in a 3 pt notch; the stretch of a fill past the pace is a step lighter, without stripes. Charts are neutral (`chartLine`, `chartArea`), with the latest reading as a dot in its level's colour (`Sparkline.level`), and no dot on a stale reading. Headline figures set the percent sign smaller (`HeadlineValue`). Provider icons and monograms carry a 0.5 pt edge and, from 20 pt, a faint shadow (`IconLift`); a mark's white tile is a step down in dark. Do not duplicate thresholds.

## Menu bar

Enabled + connected providers only:

```
  Percents:  [glyph] 2%   [glyph] 9%   [glyph] 32%
  Meters:    [glyph]|     [glyph]|     [glyph]|
```

`AppSettings.menuStyle` is Percents or Meters. Percent mode follows the most urgent open window. In Meters, a single reading and each side of a pair share the same 9×18pt rounded rectangle at every scale (the thickness of Vorssaint's bars): 1pt outline, 2.5pt corners, subtle track, then a 1pt gap around a 5pt fill with 1pt corners. Space paired bars 1pt apart and the glyph 2pt from its bars. The left bar shows the main quota and the right bar shows the second quota or a more urgent limit. The tooltip and accessibility label name the quotas. Draw used fill from the bottom of the 14pt well, its height in whole physical pixels (`MeterLayout.pixelFillLength`): at least one pixel for nonzero usage and one pixel open until 100%. The status item places the label at a whole point with its exact fitted width, so outlines and the fill's top edge never straddle two pixels on a 1× display. Loading and reset-awaiting-reading meters draw a centered neutral horizontal dash inside that well instead of an empty 0% outline. Glyphs are 16pt with one pixel between provider groups as a divider. Meter mode keeps balance text in the tooltip and VoiceOver. Menu-bar glyphs use SwiftUI shapes for Claude, Cursor and Antigravity and otherwise monochrome templates (`Tokenroom/Assets.xcassets/Glyph*.imageset` or clean transparent-mark SVGs from `Shared/UI/ProviderIcons.xcassets`), gated by `assetName != nil` so clearing `assetName` returns to the monogram everywhere. Menu-bar fill uses the level colour of each displayed window. Popover meters use the level colour with its tinted start (`MeterTrack`). No leading health dot. Provider icons in the popover and Settings are the shared `ProviderMark`. Short names: Build, Bot, Claude, GPT, Cursor. Loading, and rate limited before a first reading, use `–%`. Percents are whole numbers (`55%`, not `55.2%`). Signed-out / expired providers are omitted. Never hide an enabled connected provider. Opening the popover refreshes if the last attempt is older than 45s. Unchanged usage does not rewrite status or the menu extra. Most urgent only (stored as `highest`) prefers live readings over stale ones and keeps the provider whose shown window is most urgent, then the most used. The tooltip and accessibility label are one description per provider; a cached reading after a failed refresh or an expired session adds "last reading 2h ago".

The extra is an **AppKit `NSStatusItem`** hosting `MenuBarLabel` in a passthrough `NSHostingView`. It reads the meters and the style together, once at launch and once per batch of changes (`BatchedObservation`: 50 ms after the first change, then it watches again), and draws only a reading that differs (`MenuBarReading`); `./scripts/bench-menu-bar.sh` counts the readings. Click opens an `NSPopover` (`RestingPopover`: its view leaves the window while closed, since a hidden SwiftUI view would still redraw on every reading; its state stays and the first frame is current); a right-click or Control-click closes it and shows a native menu (Refresh, News, Settings…, Quit). Settings is `AppDelegate.openSettings`. `LSUIElement`. Install to `/Applications/Tokenroom.app`.
