# Tokenroom Apple — Meters, Details & UI Launch Arguments

## Meters and details

Meter length and ring sweep show usage. PaceTone uses each window’s forecast and reset date. On pace is blue for the primary quota and violet for its companion. Yellow through orange to red reflects how much of the remaining time would be lost before reset. Full is red. Stale or unknown forecasts are neutral. Keep the system tint in monochrome widgets and complications. Balance text and alerts retain their separate low-balance thresholds.

The X Subscription panel uses one selected weekly reading for Grok Build, Grok Bot and Cursor. Keep the chosen reading’s percentage, timestamps, state and source history together. The phone can inherit collector settings, choose its own source, or show separate plans. Existing provider links, pinned widgets and followed weekly windows resolve through the shared reading. Sample data demonstrates the full-width panel.

`MeterTrack` is a Canvas: rounded track, fill in its forecast colour with a slightly lighter tint at the start, the even pace as a notch with a slim marker, and the stretch past the pace a step lighter when use runs ahead. `UsageRing` uses the same tones around the ring, with a rounded tip and the percent sign set smaller (`HeadlineValue`), and cuts the same notch. Charts are neutral, with the latest reading as a dot in its level's colour (no dot on a stale reading). `UsageRing` draws track, fill, and notch in one Canvas, so the notch is geometry rather than a blend. `FlatMeter` is the same reading in plain shapes, one capsule with a mark on the join, for the Lock Screen, tinted widgets, and complications; it has no minimum fill. Words about pace take their colour from `Pace.concern` on every platform: ahead of pace or running out early always warns, on pace and plenty left never do; it changes no meter. `UsageFacts` (Shared/Core) turns a window into Resets / Pace / Plan / Checked facts, and says pace as "Ahead of pace", "On pace" or "Plenty left" with "N% of time left"; `UsageFactsGrid` (Shared/UI) shows them on the iPhone detail's hero (ring, "N% left", facts) and in the Mac's expanded card. Settings rows on iPhone use `SettingsRowLabel` tiles and open with a `ReadingsStatusCard`; strings are unchanged. A development-signed build on a device (`BuildSigning.usesDevelopmentCloud`: an embedded provisioning profile with `get-task-allow`; never the simulator or an App Store or TestFlight build) says so in that card, beside the version, and under Needs Tokenroom on a Mac (`BuildSigning.developmentNotice`), because it reads CloudKit's Development database and sees no released Mac.

## Checking UI without taps

Debug builds take launch arguments (they land in the standard defaults' argument domain):

- `-sampleMode YES -onboarded YES`: sample data, no onboarding.
- `-TokenroomOpen tokenroom://provider/claude` (or `news`, `settings`, `keys`, `widgets`): open a screen.
- `-TokenroomGallery home` or `lock`: every widget size and the Live Activity's Lock Screen view. `list` and `tiles` draw one style at every size, `compact` the smallest iPhone's sizes, `few` two providers, and `states` the user's own order with a limit out of sight, a stale reading, a countdown in its last hour, tinted widgets, and every provider switched off.
- `-TokenroomFollow claude`: start that provider's Live Activity.
- News destinations and retained collections are selected through native navigation. Inert News captures use `-TokenroomSnapshotNews <fixture-folder>/news.json` with a test/fixture host; sample mode alone does not suppress collectors.
- Watch: `-sampleMode YES` and `-TokenroomOpen tokenroom://provider/claude`; `-TokenroomEmpty YES` for the empty state; `-TokenroomGallery YES` for every complication and the Smart Stack card.
- `./scripts/ui-snapshots.sh <folder> [mac] [iphone] [watch]` renders every screen from sample data. The iPhone and Watch captures are XCUITest screenshots (`TokenroomUISnapshots`, `TokenroomWatchUISnapshots`, schemes of their own, not in CI). `-TokenroomSnapshotConnect YES` keeps the plan screens in an inert snapshot.

Build to a fixed DerivedData path so `simctl install` gets the fresh app, then `xcrun simctl launch <device> app.tokenroom.ios -sampleMode YES …` and `xcrun simctl io <device> screenshot`. Opening a URL with `simctl openurl` leaves an "Open in Tokenroom?" prompt; use `-TokenroomOpen` instead. Simulator screenshots don't show the Dynamic Island or Lock Screen, and `BGTaskScheduler` isn't available in the simulator.
