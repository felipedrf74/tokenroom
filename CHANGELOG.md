# Changelog

## 2.7.1 for Mac and 1.3.18 for iPhone and Apple Watch

- Orbit on Mac and Usage on iPhone and Apple Watch show up to two limits around each plan’s icon. Claude pairs the weekly limit with Fable when available. Antigravity pairs the Gemini week with its five-hour session. Extra limits appear as bars.
- Switch between Used and Left to change the numbers and the rings together. The calendar shows when each limit resets.
- On Mac and iPhone, select a plan to see its limits in place, then open its history from the summary. On Watch, tap a plan to go straight to its details.
- On iPhone, the grid adapts to the available space and text size. Balances and spending have separate sections.

## 2.7.0 for Mac

- On Mac, the popover lists plans that need attention first, then those ready to use with the most room on top, then any without a reading yet. The order holds while the popover is open.
- On Mac, each plan says how much is left and when it resets. When another limit is the one holding you back, a lock marks the blocked one, and details list every limit above the seven-day chart.
- On Mac, right-click the menu bar item for Refresh, News, Settings and Quit. In the popover, ⌘1 to ⌘9 open a plan, ⌘N opens News, ⌘, opens Settings and ⌘W closes the popover.
- On Mac, one search field in Settings finds pages, providers and keys. Add Key opens over the page you are on, and Menu Bar shows what each colour means.
- On Mac, usage comes back by itself soon after a lost connection, a sleep or an iCloud sign-in. A wait that Codex or Grok Build asks for is kept when Tokenroom restarts.
- On Mac, Tokenroom wakes the processor less often while it runs in the background: 28% to 41% less in simulated days, not measured on a real Mac.
- On Mac, a plan's details show daily spend for organizations, and what used an allowance when the provider reports it. A name Tokenroom doesn't know to be public shows as "Other".
- On Mac, pace is said in plain words: "Ahead of pace", with how much of the time is left, always in a warning colour. Details say how much a day makes a limit last until it resets.
- On Mac, Settings › News lists the labs and tools you follow, the same choices as Following in News. Claude's status-line bridge folds under its name, with On or Off beside it.
- On Mac, News has the same sections, Skills Picks and new sources as iPhone 1.3.17 below, and the same reading fixes.
- Fixed Codex being shown as signed out when OpenAI's sign-in address couldn't be found. Tokenroom now renews that sign-in at `auth.openai.com` only.
- Fixed a command-line tool's answer sometimes coming back empty when the Mac was very busy.

## 1.3.17 for iPhone — submitted 24 December 2026

iPhone, widgets and Watch 1.3.17 (1) was submitted on 24 December at 12:16 UTC and is Waiting for Review, with automatic release after approval to all users.

- On iPhone, Usage shows every plan once, under Needs attention or Ready to use, with how much is left. Rows no longer move while you look at them, unless a plan reaches its limit. A + button adds a plan or an API key.
- On iPhone, a plan's page lets you follow any of its limits that can be followed on the Lock Screen, and names the limit that blocks another.
- On iPhone, a plan that needs attention says how little is left even when it is on pace. At the largest text sizes its page shows the reset right after what is left, and a balance says once how long it lasts.
- On iPhone, Settings starts with Plans, API keys, Alerts, and Widgets and Watch. Sync and devices has its own page. Setup asks about notifications only after something is connected.
- On iPhone, Usage redraws less while it is open, and an iCloud read that never answers ends after 20 seconds instead of being tried twice.
- On iPhone, a plan's details show daily spend for organizations, and what used an allowance when the provider reports it. A name Tokenroom doesn't know to be public shows as "Other".
- On iPhone and Apple Watch, pace is said in plain words: "Ahead of pace", with how much of the time is left, always in a warning colour.
- Widgets have more even spacing and cut fewer names. They reload when an old reading is live again.
- On Apple Watch, a plan's page shows how much is left; the list still shows percent used. Old readings are marked. Complications catch up when you open the app, and the Watch wakes the iPhone less when only a Mac reads your plans.
- Live Activities and the Dynamic Island are easier to read, with words beside the colours.
- News Today is now a briefing in sections, from active incidents and the lead story to new models, tool releases and models retiring soon. Repeats of a story and runs of small releases are folded together, a story says why it is there when that differs from the one before it, and the order holds while you read.
- Skills opens on Picks, chosen on your device by real use, fit with software work and the tools you connected. ClawHub's own rankings are still there, in their order.
- News can follow Ollama, The Verge's AI coverage, Sebastian Raschka and DeepSeek's status. After an update they stay off until you choose them.
- Fixed providers that showed 0% or no plan when they answered in a form Tokenroom didn't recognise. The card now says the answer couldn't be read and keeps the last reading.
- Fixed Devin's weekly limit being treated as two different limits, Codex's extra limits changing identity, and GitHub rate limits being shown as a token without permission. Accounts without Copilot now say so.
- Fixed organization spend that counted days outside the month. The monthly estimate no longer jumps after one expensive day.

## 2.6.14 for Mac

- Wider menu bar meters make small amounts of usage easier to see. Single and paired bars share a stronger outline, and a small gap stays visible until a limit reaches 100%.
- Menu bar meters are thicker, with a gap between the outline and the fill, and they stay sharp on non-Retina displays. Each bar's height is the share used, to the pixel, and its colour follows that share: blue, then yellow from 50%, orange from 75% and red from 90%. The run-out forecast is still in the tooltip.

## 2.6.13 for Mac / 1.3.16 for iPhone

- When a plan reports two limits, the Mac menu bar can show both in a compact pair of bars. Hover to see the name and percentage for each limit. The popover shows the remaining balance when one group reaches its limit.
- On iPhone and Apple Watch, concentric rings show how much of each allowance you’ve used. Widgets keep the remaining balance visible alongside the limit that ran out.
- Meter colors now reflect your pace. Blue and purple indicate usage on track. Yellow, orange and red show increasing risk of running out before the next reset.
- Fixed stale limit warnings, repeated Cursor alerts and Live Activities following the wrong allowance. Codex sessions appear only when supported by the reading.

## 2.6.12 for Mac / 1.3.15 for iPhone

- On iPhone, sign in to a supported plan or add an API key without waiting for iCloud. Each provider’s usage appears and is saved as soon as its check finishes.
- The new **Refresh Local Usage** action in Shortcuts lets you request updates from a personal automation. Provider limits and iOS background scheduling still apply. Widgets with plans signed in on this iPhone open the app to check them.
- Changing a connection separates its readings, history and pending alerts from the previous account. A temporary renewal delay no longer looks like a sign-out. Apple Watch keeps the latest readings from other providers when a connection changes.
- The Mac build includes the shared reading, history and alert changes. It keeps existing sign-ins and the private iCloud relay.

## 2.6.10 for Mac / 1.3.13 for iPhone

- On Mac, refined all five popover styles: removed Orbit's double outer frame and gated sparkline terminal dots when history diverges from the live reading, moved Instrument to neutral carbon graphite with pace ticks aligned between LED segments, rendered Strata's pace notches cleanly across alternating bands with extra bottom scroll clearance, restored frameless frosted glass for Aurora with a constant neutral tint, eliminated duplicate red alarms in Classic, and replaced the Menu Bar style dropdown with a 5-up visual gallery and live menu-bar preview (#97).
- Across Mac and iPhone, added optical inner clearance for `100%` ring labels and round-cap compensation below 100% so near-full rings leave a visible track gap, added subtle vertical area fades to sparklines, replaced decorative hero banners in News with New York Serif editorial layouts, harmonized Mac Story Detail action pills, and aligned Skills and Models titles in serif on iPhone (#97).
- On iPhone, integrated the 7-day chart directly under a hairline-divided facts strip whose compact columns give Pace room to stay on single lines, unified pay-as-you-go balance details into a single cell, tightened the Onboarding and empty states, redesigned the shared X Subscription card, isolated the iCloud status card in Settings, aligned `How Readings Work` with a matching icon badge, and promoted quick setup actions with centered single-line rows in Plans (#97).
- On Apple Watch, kept long provider names like OpenRouter on one line with right-aligned percentages, removed orphaned separators from wrapped countdowns and pace warnings, restored balance runway forecasts on the detail screen, and cleared the background behind list footer text (#97).

## 2.6.9 for Mac / 1.3.12 for iPhone

- WatchConnectivity handoffs between iPhone and Apple Watch now negotiate a compressed wire format (`TRZ1`) with provider/source deduplication and Watch-only pace history, keeping legacy plain-JSON compatibility for older Watch builds and skipping unchanged `updateApplicationContext` pushes (#92).
- Provider and organization billing checks use bounded in-memory conditional GET (`ETag` / `Last-Modified` → `304`), incremental closed-day caching for OpenAI and Anthropic organization spend, minimum check spacing across organization and API-key providers, in-memory caching for Copilot login/fallback, xAI validation, MiniMax endpoint selection, and Devin refused credentials, plus live-burst deferral for hidden shared X Subscription aliases (#93).
- iCloud relay sync replaces unconditional parallel `sources(named:)` reads with a 1-second hedged fallback, reuses unchanged `History` and live `Source` records via `recordChangeTag`, omits unused history on Watch, complications, and silent pushes (while still syncing alert preferences on push), hash-gates hourly history uploads on Mac and iPhone, and scopes CloudKit `desiredKeys` (#94).
- News and Skills cut feed traffic by stopping large reverse-chronological RSS and Atom downloads once 30 matching entries arrive, adding persisted `ETag` / `Last-Modified` (`304`) support for ClawHub Skills, honoring RFC 9111 `Cache-Control` / `Expires` freshness and 24-hour backoff for permanent feed errors, deduplicating shared URLs within a pass, and avoiding redundant News refreshes when switching tabs on iPhone (#95).

## 2.6.8 for Mac / 1.3.11 for iPhone

- On Mac, the menu bar now shows monochrome icons for Antigravity, Devin, Z.ai, Kimi Code, MiniMax, OpenCode Go, OpenRouter, DeepSeek, Vercel AI Gateway and Anthropic API instead of text monograms, and Antigravity and OpenCode Go icons sit properly framed across Mac, iPhone, widgets and Apple Watch.
- On Mac, Most urgent only prefers live readings over stale cached ones, loading and reset-awaiting-reading meters draw a neutral dash instead of looking like 0%, collapsed popover cards show secondary window run-out warnings, and the popover supports Esc, ⌘[ and ⌘R shortcuts. Settings → Providers opens the selected provider's key sheet directly for missing or expired keys.
- On iPhone and Apple Watch, widgets open Grok Extra when on-demand usage leads on a standalone Grok Build plan while keeping the weekly route for shared X Subscription widgets, Settings keeps relative sync timestamps updating inside individual rows, and the Watch detail screen matches the shared X plan row.

## 2.6.7 for Mac / 1.3.10 for iPhone

- If Grok Build, Grok Bot and Cursor use the same X Subscription, choose its weekly quota source in Settings. One meter shows the shared allowance. Grok Build’s on-demand usage stays separate.
- On Mac and iPhone, a plan nearing a limit shows which window needs attention, how much quota remains and its reset time when available.
- On Mac, Tokenroom checks the source when a quota window resets, respecting the provider’s minimum interval and retry requests.

## 2.6.6 for Mac — released 29 November 2026 / 1.3.9 for iPhone — submitted 29 November 2026

Usage on the iPhone is live while you look at it (#84), and a refused Admin key says what kind of key it is (#85). Mac 2.6.6 is [public](https://github.com/felipedrf74/tokenroom/releases/tag/v2.6.6); iPhone, widgets and Watch 1.3.9 (1) was submitted on 29 November at 19:59 UTC and is Waiting for Review, with automatic release after approval to all users. [The delivery record](docs/release-delivery-20261129.md) has the packages, the upload and the submission.

- Opening Usage on the iPhone asks Tokenroom on the Mac for new readings. The Mac checks the providers not checked in the last minute and sends each reading as it lands, so for most providers a new number shows within seconds instead of minutes. The header says when usage is live from your Mac, says "Your Mac isn't answering" after 45 seconds without an answer, and a note says when Tokenroom on the Mac needs an update. Live readings need Mac 2.6.6.
- The Mac reacts to Claude's statusline bridge and to Codex sessions as they change, instead of waiting for its timer. It reads Codex's limits from the session only when the session belongs to the account signed in to Codex. While a session supplies readings, OpenAI's API is still called to reconcile, at most every 5 minutes.
- In the iPhone app every reading shows its own age, and a stale one says why, for example that the Mac has been quiet since a given time. The header dates from the oldest live reading. A reading older than 15 minutes, or twice its provider's check spacing when that is longer, gets an aging mark.
- Widgets reload on any change they would draw, at most every 10 minutes and within the day's budget. The app and its widgets no longer overwrite each other's newer readings.
- Adding an OpenAI API or Anthropic API key: a refused key without the Admin prefix now says it isn't an Admin key (an OpenAI project key is named as one) and which prefix the spend reading needs, instead of a generic error.

## 2.6.5 for Mac — released 26 November 2026 / 1.3.8 for iPhone — released by 29 November 2026

- On iPhone, Usage prepares all visible plan percentages, pace indicators and close-to-limit warnings together. This reduces CPU time and temporary allocations when several plans are connected.
- On Mac, the menu bar updates during bursts of provider readings. The Classic popover spends less CPU time ordering a long list of plans, and provider icons use less memory when several are shown.
- News on Mac and iPhone sorts and deduplicates the combined feeds once for all three Today sections. Future-dated items stay in the archive and become eligible for the headline or recent models when their publication date arrives.
- The app and widgets recover more usage history after an interrupted save or restart. When the main history file cannot be read, the app keeps new readings separately and reconciles them when the file becomes readable again.

## 2.6.4 for Mac — released 21 November 2026 / 1.3.7 for iPhone — submitted 21 November 2026

Readings and News say what they know, on every device (#80). Mac 2.6.4 is [public](https://github.com/felipedrf74/tokenroom/releases/tag/v2.6.4); iPhone, widgets and Watch 1.3.7 (1) was submitted on 21 November at 10:42 UTC and is Waiting for Review, with automatic release after approval to all users. [The delivery record](docs/release-delivery-20261121.md) has the packages, the upload and the submission.

- After a reset with no new reading, every meter, ring and gauge is empty, with no pace tick, and VoiceOver says "Reset, awaiting reading".
- A stale reading says how old it is: the menu bar's hover and VoiceOver text, Close to a limit, the iPhone detail ("22% left at last check") and the Watch Smart Stack ("As of 3:10 PM").
- A missing or unreadable number no longer becomes 0% or $0. Where it carries the whole reading (Cursor, Claude weekly, OpenRouter, xAI billing), the last reading is kept and shown as stale; where it is one part of an answer (Claude extra usage, Grok on-demand, the Kimi booster, a MiniMax lane), that part is left out. OpenRouter's lifetime spend is "All time". Organization spend fails the read on a malformed row, a bucket without results, a non-finite amount or paging it can't follow.
- A run-out before the reset shows in captions, the Pace fact and on the Watch (on Classic's collapsed card only when it needs attention). It is coloured, warned about and listed in Close to a limit only when the window is ahead of pace or the run-out is tight or critical.
- A banked reset stops counting once it expires. Sample data can't start a Live Activity, and a visible Follow or Stop does what it says.
- The Smart Stack never swaps in another window and keeps the percentage on screen; Watch rows name their window. A Lock Screen balance has no percentage meter.
- News tells apart waiting for the first check, sources that couldn't be checked, and a quiet briefing. Dedupe uses a version only from a release tag or a release-name title. Source detail dates come from the publisher; a status source shows its latest incident update.
- "Even daily pace" and "Most urgent only" replace "Daily allowance" and "Highest only" (the stored value is unchanged). Classic's collapsed card keeps one actionable warning, and Close to a limit has "Show N more".
- When iCloud can't be used, iPhone onboarding leads with adding a key or signing in on the iPhone. Plan sign-in is offered only where the iPhone can keep a session, and an unusable iCloud gets one explanation on every screen.
- A development build on an iPhone says so in Settings, beside its version and under Needs Tokenroom on a Mac. It uses a separate iCloud from the App Store's, so it never shows a released Mac's readings; from 15 to 18 November that went unnoticed on the maintainer's iPhone and looked like a sync fault.

## 1.3.6 for iPhone — submitted 18 November 2026

You choose which providers the iPhone's widgets show, their order, and how each widget lays them out (#77). Build 1.3.6 (1) was submitted on 18 November at 17:19 UTC and is Waiting for Review, with automatic release after approval to all users; [the delivery record](docs/release-delivery-20261118.md) has the package, upload and submission. Nothing in the Mac app changed, so Mac 2.6.3 stays the current release.

- Settings › Widgets, Live Activity & Watch has a switch for each provider and two orders: most urgent first, as before, or your own, set by dragging. It applies to every Tokenroom widget on the iPhone, Lock Screen included. A widget set to one provider still shows it.
- In your own order a reached limit doesn't move a row. If it's below the last row a widget shows, the widget's header names it.
- Each Home Screen widget has a Style: List, Tiles, or Recommended (a tile on Small, the list on Medium and Large). Touch and hold a widget and tap Edit Widget.
- Every row names the limit its figure measures. Figures and reset times line up down the widget, and a reset in its last hour no longer sits beside the provider's name.
- Small and Large can show a second limit under the first, as a thin meter.
- Reset times count down by the second only in their last hour; before that they read "23h" or "2d 22h", and "12d" past three days.
- The header says when the readings shown were last checked.
- A widget showing OpenRouter or Vercel AI Gateway no longer stays blank: their icons were larger than WidgetKit accepts in a widget.

## 2.6.3 for Mac — released 16 November 2026 / 1.3.5 for iPhone — released 17 November 2026

Usage from a Mac reaches the iPhone, its widgets and Apple Watch in about half a second, however long Tokenroom has been syncing. [The measurement and the decision](docs/usage-direct-read-20261116.md) are recorded with it. Mac 2.6.3 is [public](https://github.com/felipedrf74/tokenroom/releases/tag/v2.6.3); iPhone 1.3.5 was submitted on 16 November and Apple's public US and Portugal listings show it released on 17 November at 20:52 UTC. [The delivery record](docs/release-delivery-20261116.md) has the packages, the upload, the submission and the installations.

- Reading everything Tokenroom keeps in iCloud from the beginning took 66 requests and 20 to 25 seconds against a zone holding 33 records, and the readings came last. It grows with every save. Widgets have 5 seconds, complications 6, the Watch 10 and the iPhone app 20, so a newly started reader never finished.
- Readers now ask iCloud which devices send readings and fetch those records by name: about half a second, whatever the history. A new install, a new Watch and a widget without a saved copy find every device straight away.
- A device leaves the list only when iCloud confirms its record is gone. One that iCloud couldn't answer for keeps what was shown.
- Charts and the shared alert choices arrive with the same read.
- The iPhone sends its own readings after a relaunch without waiting on that read. It sends only after a read succeeds.
- Old alert records are found with a query on the Mac and the iPhone.
- `Tokenroom -TokenroomSyncProbe YES` on a Mac times each kind of iCloud read and exits, without starting a check or writing anything.

Mac 2.6.2 was released on 15 November with the earlier change (#73), and iPhone 1.3.4 was released on 16 November; neither has an entry of its own here.

## 2.6.1 for Mac — released 14 November 2026 / 1.3.3 for iPhone — submitted 14 November 2026

Usage recovers more reliably after sleep, a lost connection or temporary credential-access problems. Mac 2.6.1 is public and installed on both Macs; mobile 1.3.3 is Waiting for Review, with automatic release after approval to all users. [The delivery record](docs/release-delivery-20261114.md) binds the packages, upload, accepted submission and installations to their source.

- Mac checks resume after waking even when sleep cancelled the previous check.
- One connected provider can recover after a network interruption; another provider's missing login no longer prevents that recovery.
- Pending readings reach iCloud when its existing send allowance opens, without waiting for another provider collection. Server-requested retry waits remain respected.
- The iPhone keeps newer readings and source removals received by its widgets instead of replacing them with an older in-memory snapshot.
- Credential discovery has a bounded wait and shares blocked lookups. A temporarily unreadable Keychain item keeps its provider visible without consuming a usage request.

The Mac release also includes the previously unreleased News, Watch/widget delivery and sign-in changes documented in the 7 November preparation below. Mobile 1.3.2 was publicly released on 13 November 2026; 1.3.3 adds the recovery corrections from #69.

## 2.6.1 for Mac and 1.3.1 for iPhone — 7 November 2026

Mac 2.6.1(1) and iPhone, widgets and Apple Watch 1.3.1(1) carry News (#60), Watch and widget delivery (#61), the end of Claude sign-in on the iPhone (#62), and the Following caption fix (#64). iPhone 1.3.0(1), released on the App Store on 7 November 2026 at 19:56 UTC, has only the UI overhaul from #58 (under 2.6.0, below). Build 1.3.0(2), uploaded the same day with these changes, was never submitted.

On every device

- News checks release and status feeds every 5 to 15 minutes, voices and discussion every 30 minutes to 3 hours. On the Mac, News has its own refresh loop, no longer tied to iCloud sharing.
- News adds Import AI, Interconnects and Latent Space, Techmeme and Hugging Face discussion, Mistral's news, and GitHub, OpenRouter and xAI status. Updates turn nothing on silently: a dismissible card offers the new sources. Following says whether a voice links to its X profile or its website.
- Being offline isn't a feed failure, and the banner names a feed only when it's gone or has failed for over an hour. The ChatGPT & Codex changelog reads again (it had outgrown its size limit).
- Skills keeps its last good list for each sort, backs off after a server error, and says community uploads aren't reviewed.

iPhone, widgets and Apple Watch

- Coming forward checks News older than 15 minutes, and background refresh checks News alongside usage.
- Apple Watch keeps and applies a reading the iPhone hands over while its app is closed, or while its iCloud is off or failing. A provider re-checked with unchanged numbers still reaches the Watch.
- Widgets and complications reload 5 minutes before a reading turns stale. The Live Activity reads "As of …" once its reading is an hour old.
- A plan sign-in rides out a busy token server (429 or 503) instead of asking to sign in again. The iPhone pauses reading a plan while your Mac reads it, and pull to refresh still reads it.
- Claude can't be signed in to on the iPhone any more: Anthropic's terms don't allow other apps to offer a Claude.ai login or keep its tokens. Settings › Plans lists Claude under Needs Tokenroom on a Mac, a Claude reading a Mac sends still shows, and a Claude sign-in an earlier version kept is deleted from the iPhone's Keychain on launch, with no request to Anthropic. Codex, Grok Build, Cursor and Grok Bot still sign in on the iPhone. The Mac is unchanged.

## 2.6.0 for Mac — released 6 November 2026 / 1.3.0 for iPhone — released 7 November 2026

Mac 2.6.0(1) is [publicly released](https://github.com/felipedrf74/tokenroom/releases/tag/v2.6.0), and iPhone, widgets and Apple Watch 1.3.0(1) was released on the App Store on 7 November 2026 at 19:56 UTC. Both carry the UI overhaul from #58.

On every device

- Colour now means something. Percentages stay in ink until a limit is critical, charts are neutral with a dot at the current level, and controls are blue.
- Meters are flat, the pace mark is finer, and rings have a cleaner notch. Fewer boxes: facts sit in plain columns.

Mac

- The Orbit popover is about a third shorter with the same providers: smaller rings with a pace mark, and one caption line.
- A provider's page puts its name in the header and its ring beside the text, so more of the page fits. An expired session is a row, not a card that pushes the others away.
- The menu bar uses Cursor's and GitHub Copilot's own marks, at the same widths as before.
- Settings > Providers has a flatter header and one unofficial note per section, with Sign In on the provider's own line. News has fewer cards and a neutral sidebar.

iPhone, widgets and Apple Watch

- Usage doesn't repeat its alarm: Close to a limit is calm, and plans sit under All plans with their full names.
- A provider's page has one title. Welcome leads with one action, and the other ways in share a list. Long Settings notes move behind How Readings Work.
- News drops the status card, keeps its main story to two lines, and puts actions under the title.
- Widgets show the pace mark, and the large one uses its full height. On the Lock Screen and tinted watch faces, meters are ink, so a critical one stays bright.
- Apple Watch shows the title in ink and leads a provider's page with its reading, then the plan.

## 2.5.3 for Mac — released 2 November 2026

Mac 2.5.3(1) is [publicly released](https://github.com/felipedrf74/tokenroom/releases/tag/v2.5.3). The iPhone, widgets and Watch app code and versions are unchanged. [The delivery record](docs/release-delivery-20261102.md) binds the package to the merged source.

- Orbit is the default usage popover, with larger percentages, circular meters and a focused provider detail. Instrument, Strata, Aurora and the original Classic presentation are available from the palette button and Settings > Menu Bar; the choice is saved on this Mac.
- Provider details show remaining quota, an even daily allowance until reset when applicable, seven-day usage, consumption versus elapsed time, and existing run-out forecasts. Stale readings and elapsed limits retain their explicit labels and do not create new usage advice.
- API balances, secondary limits, banked resets, sign-in controls, refresh, News and iCloud status remain available in every style.
- Grok Bot reads its own desktop login, so being signed in there no longer requires a Cursor login.
- Sign In asks macOS for access to Grok Bot's existing login. A one-time authorization remains usable while that login is unchanged, without a second access dialog.
- Opening the Grok Bot authorization dialog keeps the other providers responsive. Automatic updates check the complete Keychain permission before reading the login.
- A signed-out, unreadable or rejected Grok Bot login never switches to another saved account.

## 2.5.2 for Mac — released 31 October 2026 / 1.2.2 for iPhone — submitted 31 October 2026

Mac 2.5.2(1) is [publicly released](https://github.com/felipedrf74/tokenroom/releases/tag/v2.5.2) and installed on this Mac. iPhone, widgets and Apple Watch 1.2.2(1) is in TestFlight and submitted to App Review (Waiting for Review), released automatically once approved. Both carry the fixes from #50. [The delivery record](docs/release-delivery-20261031.md) binds both to their source.

Mac

- The popover's "Checked …" leaves out providers you're signed out of, and "Couldn't sync with iCloud" opens Settings › iPhone & Watch.
- Turning a provider off, renaming the Mac, or turning iCloud back on reaches the iPhone at once, even while a send is still out. A blank "Name on iPhone" shows as "Mac".
- Settings › Alerts says where alerts go when Send readings to iCloud is off. Searching Settings hides empty sections, and VoiceOver reads each provider switch's on or off.
- Copilot keeps its meter one request into overage. An expired Kimi CLI login gives way to the key in Claude Code's settings. Codex's banked-reset dates match the number of resets.

iPhone and Apple Watch

- A plan sign-in whose renewal isn't saved yet no longer asks you to sign in again. Cursor and Grok Bot sign-ins say the sign-in page expired, not the code.
- The Lock Screen widget's note no longer repeats its row, widgets reload less often for an old reading, and long provider names shrink to fit. Follow Usage in Shortcuts says when Live Activities are off.
- An older iPhone asks for an update when a newer Mac's readings can't be read.

On both

- Limit names keep what tells them apart: "Gemini 5-hour" and "Other models 5-hour", "Opus weekly limit", "daily limit".
- News excerpts show dashes and quotes instead of "&mdash;", and feeds and Skills load with less work on the main thread.

## 2.5.1 for Mac — released 30 October 2026 / 1.2.1 for iPhone — released 30 October 2026

Mac 2.5.1(1) was [publicly released](https://github.com/felipedrf74/tokenroom/releases/tag/v2.5.1) and installed on this Mac, until 2.5.2 replaced it on 31 October. iPhone, widgets and Apple Watch 1.2.1(1) was approved and released on the App Store on 30 October 2026 (the App Store lookup shows it released at 18:01 UTC). Both carry the new finish for meters, rings and icons, and fresher readings on the iPhone (#42). [The delivery record](docs/release-delivery-20261030.md) binds both to their source.

Meters and icons, on every device

- Meters and rings fill in their level's colour, from a lighter tint where they start to the full colour at the tip, so 23% and 78% no longer start the same blue. Rings end in a shadowed cap, like Activity rings.
- The percent sign is set smaller than the figure.
- Provider icons get a fine edge and a soft shadow.

Mac

- The popover's header shows a small iCloud mark while the iPhone and Watch are getting readings, and says "Couldn't sync with iCloud" when sending fails.
- Cards respond to the pointer, and captions say "resets in 3d 1h" instead of "3d 1h".
- Settings and News have symbols; Quit moves into the ⋯ menu, and ⌘Q still works.
- An unchanged reading goes to iCloud every 9 minutes instead of every 30, so the iPhone's "checked" time follows the Mac's own checks.

iPhone and Apple Watch

- While Usage is open, the iPhone looks for new readings every 2 minutes, also on a provider's page. The subtitle says when the newest reading was checked.
- Each tile says on one line where its reading came from and how old it is. A provider's page shows how much is left next to its ring.

## 2.5.0 for Mac — released 22 October 2026 / 1.2.0 for iPhone — released 22 October 2026

Mac 2.5.0(1) was [publicly released](https://github.com/felipedrf74/tokenroom/releases/tag/v2.5.0) and installed on this Mac, until 2.5.1 replaced it on 30 October. iPhone, widgets and Apple Watch 1.2.0(1) was approved and released on the App Store on 22 October 2026. Both carry the iPhone plan sign-in (#38) and the product audit's fixes with faster News (#39). [The delivery record](docs/release-delivery-20261022.md) binds both to their source.

iPhone and Apple Watch

- Sign in to Claude, Codex, Grok Build, Cursor and Grok Bot on the iPhone, in Settings › Plans, on each company's own page. The iPhone then reads those plans itself, with no Mac, and sends the readings to the Watch and widgets. One Cursor sign-in also reads Grok Bot. Sign-ins stay in the iPhone's Keychain and are never synced.
- A renewal never sends a refresh token again after an unclear answer. An offline renewal reads as a connection problem, not as a reason to sign in again.
- The App Store name becomes "Tokenroom: AI News & Usage", with the subtitle "Usage limits, resets & alerts". The Home Screen name stays Tokenroom.

News, on both

- News checks hourly in the background and every 5 minutes while it's on screen. A failed feed is retried after 5, 15, 30, then 60 minutes, and a Retry-After is honoured.
- New sources: Gemini CLI, Copilot CLI, OpenCode, Claude Code's what's new, Claude Agent SDK, Claude Skills and Google DeepMind.
- New is more accurate. A post dated before your last visit still counts; a newly followed source's back catalog doesn't. Releases and commits are dated by when they happened. A post on both Google blogs shows once, and a day's Claude Skills commits fold only when they update the same thing.
- Each feed shows as it arrives, and folding the list runs off the main thread.

Usage, iCloud and alerts, on both

- A device that isn't signed in to a provider no longer hides another device's reading. A reading dated ahead of the clock doesn't win.
- Widgets and the Watch reload when a reading is live again, and not for unchanged heartbeats.
- After you delete Tokenroom's data in iCloud settings, devices that notice don't put it back until you start again.
- A held run-out alert follows newer readings and never quotes a time that has passed. A window missing from one reading still alerts when it returns. Devices announce a crossing once.
- xAI spend, GitHub and Copilot rate limits, and MiniMax Coding Plan errors are read correctly.

Mac

- Claude renewal writes back only into the exact Keychain item it checked, which fixes a duplicate item that could sign Claude Code out. A renewal that couldn't be written back no longer holds off another Claude login for good.
- iPhone sync turned off mid-send stays off, and each iCloud call gives way after 20 seconds.
- Turning a provider on, or changing the refresh interval, applies at once. After a wake with no network, a check is retried once, 45 seconds later.

## 1.1.1 for iPhone — released 13 October 2026

- iPhone News follows the selected editorial concept: a compact masthead, portrait lead artwork, official source marks and grouped release rows with inline Save and More actions.
- Following uses branded rows with local follow switches. Skills separates its ranking, attribution and metrics; Saved groups reading snapshots with removal and Undo. Collections and reading details share the visual style.
- Search opens on demand from the masthead, and source/collection search remains visible. A compact source-status link opens complete check/failure details and retry controls.
- Larger text stacks controls and artwork, uses menus for section/ranking selection and keeps short browsing previews with full supplied summaries in the reader. Control icons retain 44-point tap targets.
- Undo survives adaptive hero/reader layout changes and identifies the originally removed story if the lead changes. Short lead headlines retain a 44-point tap target. Article freshness stays distinct from model checks, and native News links use the accessible light/dark accent text color.

iPhone 1.1.1(1) is [publicly released](https://apps.apple.com/pt/app/tokenroom-ai-usage-limits/id6816126110), confirmed on the live official US/PT pages after Apple approval and manual release. Source `740f9a0`, both pre-publication CI runs and all signed inputs passed their fresh recheck. [The delivery record](docs/ios-news-release-delivery-20261012.md) separates qualification, approval, public availability and completed conservative cleanup. [Release checks](docs/ios-news-release-checks-20261012.md) retain the native and signed-package evidence. Mac 2.4.1 remains the published Mac package and both installed copies were freshly verified.

## 2.4.1 for Mac — released 12 October 2026

Mac 2.4.1(1) is [publicly released](https://github.com/felipedrf74/tokenroom/releases/tag/v2.4.1) and installed on both Macs. [The delivery record](docs/mac-news-release-delivery-20261012.md) binds the release to its source, exact-revision CI, public download and installation checks. Mobile 1.1.0(1) is unchanged.

- Mac News uses an editorial briefing with a lead illustration, a release rail, compact grouped updates and branded model cards. Following, Skills, Saved, collections and reading details share the desktop style and adapt to smaller windows.
- Save and More actions stay inline. Source controls and ranking filters use native segmented controls, while original links and sharing remain in reading details.
- Today reports how many followed feeds are current, delayed or not loaded, with model freshness separately. A delayed feed no longer makes every source appear out of date.
- Feed excerpts use the first meaningful supplied summary, clean HTML once and preserve literal code examples. Older cached excerpts refresh from their public source on its next due check without changing saved/read identity.

## 2.4.0 for Mac — released 11 October 2026 / 1.1.0 for iPhone — released 12 October 2026

Mac 2.4.0(1) is [publicly released](https://github.com/felipedrf74/tokenroom/releases/tag/v2.4.0) and installed on both validated Macs. Mobile 1.1.0(1) was approved and released on 12 October 2026 at 15:07:19 UTC, confirmed by Apple’s public US and PT listings. Its earlier Waiting for Review state is retained as a dated checkpoint in the delivery record. [The delivery record](docs/news-release-delivery-20261011.md) separates source qualification, publication, installation and remaining integration limits.

- Mac News readers offer native Back and Command-[ while keeping Check Now and News Settings accessible on pushed pages.
- Saved balance references bind their amount to USD or CNY. Region changes never convert an old reference; ambiguous legacy Moonshot/DeepSeek references need explicit confirmation. Cached phone/widget/Watch meters obey the same currency guard. Monetary history and runway also require the same currency; a region change keeps percentage history and starts a new monetary segment.
- Updated collectors coordinate reset-window alerts atomically in private iCloud, including reset-bound budgets, and adopt existing legacy records without creating notification aliases. Full coordination requires updated writers; nil-reset balances and banked alerts retain their existing semantics.

- Queued News checks use the latest alert/quiet-hour preferences even after a slower cached request.
- Unsave removes every saved copy of a folded story; Undo restores the original snapshots together.
- Source pages support native search across their complete retained feed family.
- App-owned iPhone XCTest and explicit snapshot roots isolate preferences, cache/history/locks and keys; lifecycle and UI actions respect the inert policy. News fixtures remain read-only. Production and inert iPhone roots use separate scene compositions, so the inert root omits background-handler registration and compiles correctly.

- News has Today, Following, Skills and Saved on iPhone and Mac, with compact story cards, full reading details, native sharing, source dates, read markers and local saves with undo.
- Follow curated voices through their public article feeds and X profile links, and opt in to official provider status. Existing tool and lab choices are preserved; personal resets remain in Usage.
- Discover ClawHub skills by Trending, Most downloaded or Newest, with owner-qualified links, ranking definitions, check times and declared requirements. Listing metadata is read only; Tokenroom does not install or run skills.
- Saved metadata survives feed rotation and unfollowing. Titles, links and bounded excerpts remain available offline on this device. News navigation and section actions adapt to accessibility text sizes.
- News safely handles malformed model metadata, keeps archive models out of new counts, preserves original skill ranking positions and stops later Mac checks when News is disabled.
- Atom feeds retain nested titles and supplied excerpts. Skills keeps usable rankings after malformed responses, shares one request deadline across readers and respects Mac News enablement before dispatch.
- News collections explain source health across paired tool feeds and provide targeted recovery. First voice archives stay quiet after retry/refollow, failed library actions keep undo, and Skills preserves the latest result, error and rate-limit state across concurrent checks and navigation.

- The menu bar, Home Screen and Lock Screen widgets, Apple Watch list, and complications lead with the open window that needs attention soonest. The week stays beside it when that window is a different one. A provider card still headlines its primary window. Highest in the menu bar follows that same urgency.
- A run-out the collector already measured stays after the reading goes stale, labeled projected, until the window resets. Close to a limit keeps a stale window that is still at 80% or still projected to run out. A threshold alert still waits for a live reading. The run-out alert can go out once from that projection, and it says the percentage is from the last check.
- The iPhone app and its widgets claim a key check together, so the two cannot call the same provider at the same time. A check cut short puts its attempt back only when a newer claim has not taken the slot.
- Stale projections honor a collector's explicit no-run-out measurement and use each history sample's own percentage. Projected alerts respect quiet hours as their run-out time passes, exclude money budgets, and stay single even if the provider moves a reset time.
- A timed-out key check keeps its lease until the physical work ends, recording a late Retry-After before another check can start. Changing a key fences the old check's cooldown and cancellation writes.
- An iPhone provider detail explains when its reading was removed or aged out instead of leaving a blank page.
- The Mac's iPhone & Watch settings summary reflects the real sync state instead of saying Sending whenever sync is enabled.

## 1.0.3 — 2026-10-05

Tokenroom for iPhone and Apple Watch 1.0.3, the App Store release of the Mac 2.3.1 reliability work. The source tree kept its 1.0.2 version; the uploaded build was numbered 1.0.3.

- More reliable iCloud updates and fresher Apple Watch readings.
- Better recovery when an iCloud account changes.
- An accepted notification is not sent again, and one that could not be scheduled is tried again.
- Last-checked times stay on the last successful check, and a failed refresh says so.
- Replacing an API key and cancelling sign-in leave the previous credential in place.

## 2.3.1 — 2026-10-04

Tokenroom for Mac 2.3.1. The upload was numbered 2.3.1; this tree's version file stayed 2.3.0.

- More reliable incremental iCloud reads and Watch refresh handoffs.
- Notification acknowledgements survive an account change, and a schedule that did not succeed can be tried again.
- The Mac header shows the oldest successful provider check. A failed or skipped refresh does not move it.
- Safer API key replacement, sign-in cancellation, and credential redirect handling.

## 2.3.0 — 2026-10-01

Tokenroom for Mac 2.3.0. It includes the 2.2.4 Claude fix below; 2.2.4 was not published on its own. The iPhone and Apple Watch app 1.0.2, build 1, has the same changes and goes to the App Store after 1.0.1, which is in review.

On the Mac:

- Meters show the even pace as a notch through the bar, and the stretch past it is striped when use runs ahead of pace. A sliver of use is drawn at its size.
- A provider's details show when it resets, how the pace looks, the plan, and the last check as a small grid. One-line rows say when each limit resets.
- Settings is one window with a sidebar: search, then Essentials, Usage, and More. Each page opens with a short summary, and providers carry tags such as Unofficial, Key, Admin key, and Detected.
- News keeps itself current while its window is open, every 15 minutes, so Check Now is optional. A feed that fails waits an hour before it's tried again.
- Running the tests no longer starts the app's own checks of this Mac's logins.

On iPhone and Apple Watch (1.0.2, not yet submitted):

- The same meters. A provider's page opens with a ring and when it resets, how the pace looks, and the plan.
- Settings shows iCloud's status at the top, and how many keys this iPhone has.
- The News tab keeps itself current while it's open. What arrives while you read isn't counted as new again afterwards.
- On the Watch, a provider's page leads with a ring, and readings from the iPhone say "From your iPhone".
- Groundwork for using Tokenroom without a Mac is in and switched off. The iPhone still has no plan sign-in.

## 2.2.4 — 2026-10-01

Tokenroom for Mac 2.2.4. The iPhone and Apple Watch app stays 1.0.1, build 3.

- Claude's usage check renews an expired access token again and writes the new login back with the `security` tool, which that item already trusts. It does not open the item itself and does not ask for the login password. iPhone and Apple Watch show that reading again once the Mac has refreshed it.

## 2.2.3 — 2026-09-30

Tokenroom for Mac 2.2.3. The iPhone and Apple Watch app stays 1.0.1, build 3.

- Claude's usage check no longer asks for the login keychain password. Tokenroom reads that login with the `security` tool only when the item already allows it, once. It does not open the item itself, because that call waits on the keychain and the check never finishes. The login is left for Claude Code to renew, so Tokenroom does not replace its access list.

## 2.2.2 — 2026-09-30

Tokenroom for Mac 2.2.2. The iPhone and Apple Watch app stays 1.0.1, build 2.

- The Mac menu no longer stays on “Updating…”. Keychain reads run one at a time, and a usage check that doesn't come back still ends, so the last reading stays and the menu moves on. Claude, Grok Build, and Codex stay signed in.

## 2.2.1 — 2026-09-30

Tokenroom for Mac 2.2.1, and the iPhone and Apple Watch app, 1.0.1.

- Claude, Grok Build, and Codex stay signed in. Tokenroom renews an access token in that tool's own login before it expires and writes the new access and refresh tokens back, so a check no longer asks you to sign in every few hours. Turning a provider off still does not sign the tool out. Other providers are unchanged.

## 2.2.0 — 2026-09-28

Tokenroom for Mac 2.2.0, and the iPhone and Apple Watch app, build 5.

- Settings keeps key-validation results tied to the exact key and account tested. Invalid budget input preserves the saved amount. Alert preferences retry concurrent iCloud edits without losing another device's changes. Provider controls have clearer labels, search, and a compact Claude Advanced section.
- Usage now ages each provider's reading independently: after an hour it is marked stale, and after seven days it is hidden. An exhausted secondary limit gets its own warning and affects urgency even when the headline window is healthy. After a reset, the measured amount remains available but the interface says “Reset · awaiting reading” until a new check confirms usage.
- The Watch retains the newest per-provider checks, honors removals, keeps saved readings beside connection errors, and prevents old phone data from reappearing after iCloud sign-out. It can adopt a complication-validated cache while the Watch app remains alive. Widgets, complications, and Live Activities use the same freshness and reset presentation rules.
- News retries failed sources independently, checks newly followed feeds promptly, and shows freshness or failure on the page being read. New markers remain stable during a visit. Search, Show More, clearer price units, and larger-text layouts improve discovery.

Source review found no confirmed defect. Runtime, accessibility, and paired-device acceptance remain open because the new regression methods and device checks have not been run.

## 2.1.1 — 2026-09-26

Tokenroom for Mac 2.1.1, and the iPhone and Apple Watch app, build 4.

- GitHub Copilot shows its own icon on the Mac, iPhone, widgets, the Live Activity and Apple Watch, instead of "GH". Only xAI API keeps its monogram, until its kit is added.
- iPhone: the welcome screen's four features line up on their column's leading edge, and the alerts line mentions the run-out alert ("Alerts before a limit runs out").

## 2.1.0 — 2026-09-26

Tokenroom for Mac 2.1.0, and the iPhone and Apple Watch app, build 3.

### iPhone
- The Usage tab is a grid of tiles, one per plan: the weekly (or monthly) limit as a ring and the 5-hour limit as a bar, each with the even-pace mark and when it resets, or when it runs out if that comes first. Balances show what's left.
- **Close to a limit** leads the tab: every limit at 80% or more, or on course to run out before it resets, most urgent first, with Follow on Lock Screen for the first. It replaces Next up.
- Tiles keep their places while you look: they re-rank by urgency when you open the tab, come back to the app, or pull to refresh. At the largest text sizes they stack one to a row, and Close to a limit puts each limit's name under its provider's.
- New models and updates are counted on the News tab's badge rather than on the Usage tab.

- News opens on **Today**, a short daily paper about your tools: what's new since you last looked, one top story (the newest model from a lab you follow, with its context window and prices), more new models, each tool's own changelog and releases with up to three headlines, and models retiring soon. Filters show Models, Announcements (newest first, by day), and Retiring. Headlines are set in New York.
- A release that's in two of a tool's feeds shows once, noting the other ("Also in Claude Code releases").

### Mac
- The News window has a sidebar: Today, Models, Announcements, and Retiring with what's new in each, then the labs and tools you follow. Today shows the top story beside the newest models, then each tool's news in two columns, then models retiring soon. Search finds titles across all of it.
- The popover's News button and its "new models" and "updates" pills always open the window on their section, even when it's already open on a lab, a tool, or a search.

### Alerts, on iPhone and Mac
- A new alert when a limit is on course to run out before it resets: "Claude: 5-hour limit runs out at 10:18 AM" with how long before the reset. For 5-hour limits once at least half is used; for weekly and monthly limits when it's at least a day early. One running out within the hour comes through quiet hours. A Mac projects it from its frequent readings; an iPhone reading its own API keys, from its recent readings, so a burst or a pause counts.
- 5-hour limits and weekly or monthly limits have their own 80% and 95% switches, and their own "Before it runs out", in Settings › Alerts on both. Choices saved before keep the same levels for both.
- Sessions are called "5-hour" everywhere: alerts ("80% of 5-hour limit used"), the Live Activity, the provider screen, widgets, the Watch, and the Mac's cards.
- The Live Activity's meter shows the even pace, and follows the alert levels for its kind of limit. With "Before it runs out" on, it also alerts once when the window it follows is on course to run out.

### Provider icons
- Providers show their own icons on iPhone, in widgets and the Live Activity, on Apple Watch (inside each plan's ring), and in the Mac's popover and Settings. The Mac's five app icons are joined by official marks from each provider's brand page or GitHub: Antigravity, Devin, Z.ai, Kimi Code, MiniMax, OpenCode Go, OpenRouter, DeepSeek, Moonshot, Vercel AI Gateway, and Anthropic API (OpenAI API shares OpenAI's). GitHub Copilot and xAI API keep their monograms for now, as do widgets the system tints.

### Readability
- Small orange and red text (pace lines, "Runs out", New, warnings) uses darker and lighter shades that read at 4.5:1 or better in light and dark; the brand orange stays for buttons, big numbers, and the icon.

## 2.0.1 — 2026-09-26

Fixes from an independent review of 2.0, for Tokenroom for Mac and the next iPhone and Apple Watch update.

### Mac
- Signing in again, or adding or replacing a key, checks that provider at once instead of after its usual spacing (5 minutes for Claude, 15 for Anthropic's cost report), and lifts a "too many requests" wait the old login earned.
- Refreshes asked for while a check is running share one more check instead of overlapping, a slow iCloud no longer holds up the next check, a check cut short by sleep isn't counted as a failure, and waking always checks again. A check made while the Mac was still offline after waking doesn't delay the next one, and setting the clock back no longer stops automatic checks.
- Claude: a "too many requests" answer no longer hides newer status-line readings. Opus, Sonnet, and the other windows only Claude's own call reports stop showing 30 minutes after it, and never past their reset.
- Claude's status line on its own shows the session again when Claude Code reports no weekly window, and the card says a reading came from the status line without dating it by the wrong source.
- The status-line bridge keeps no copies of `~/.claude/settings.json`, and deletes the ones 2.0.0 kept when Tokenroom starts. It keeps a UTF-8 BOM and CRLF line endings, and refuses a file it can't change in place (a second `statusLine`, UTF-16, a trailing comma, a file or folder it can't write) rather than rewriting it. A settings file that links elsewhere, such as dotfiles other Macs share, is left alone: Settings says what to change, and says so when 2.0.0 replaced such a link with a file.
- Cursor and Grok Bot use the token in Cursor's database when the Keychain's has expired or is refused, and after a refusal go to it first until Cursor signs in again. That database is copied only when it can't be read in place.
- Copilot's key sheet fits the window, and replacing a token keeps the plan chosen with it. Copilot keeps one history and one set of alerts whether it's read with the login or a token (the week recorded from a token in 2.0.0 carries on), and isn't labelled unofficial when read with a token.
- ⌘, no longer opens a second Settings window. The Headroom notice offers Launch at Login. One-line rows say why a reading is old, and the week's line is described for VoiceOver.
- An xAI team with only prepaid credits isn't shown as spending them.
- A key saved by a Tokenroom built from source is no longer lost when the signed app moves it into its own keychain.

### iPhone and Apple Watch
- Opening Tokenroom without iCloud (offline, or a CloudKit error) keeps your Mac's readings in the app, the widgets, and on the Watch; signing out of iCloud clears them.
- Opening the app reads your keys again even right after a background update, and a refresh asked for during another runs after it instead of being dropped. An iCloud call that never answers no longer stalls refreshing, and a silent push answers iOS within 25 seconds.
- The Live Activity ends at its reset and shows as reset once it passes, and following again doesn't start a second one, even while an ended one still shows. A reset time the provider moves keeps it going. Its 80% and 95% alerts follow your alert choices and quiet hours.
- A new budget or reference, or a newly saved key, shows at once, also on a reading saved before the app's next check, and the budget field names the balance's currency.
- A saved reading no longer shows faded when a widget read it again after the app's check failed.
- Widgets keep to hard time limits and to WidgetKit's daily budget, share one refresh when several are due, keep other devices' readings when iCloud is slow, and date "Updated … ago" from the readings themselves. Widgets and complications show a balance's amount instead of an empty gauge, sample data is labelled everywhere, and the Watch's rectangular and inline complications open the list. The Watch reloads complications only for changes that matter and doesn't go back to older readings.
- Readings your widgets take count toward the week's history, one an hour for each provider, and none is lost when the app records them.
- Follow on Next up follows the window it shows, a Follow that fails says why, and "Connect your Mac › Done" closes the welcome screen.

### Alerts
- Alerts no longer replace each other when several arrive before you look.
- A balance that runs low across midnight (UTC) alerts once. The low-balance switch works on its own, and a balance with a reference set only on the iPhone alerts from the iPhone.
- Alert choices changed on the Mac and the iPhone no longer undo each other, even two quick changes on the iPhone or different alert levels changed on each, and one changed on a Mac while iCloud was away goes out later. Quiet hours follow the iPhone's time zone when it changes. A Mac on 2.0.0 and an iPhone reading Copilot with a token no longer both alert.
- A held alert says how long is left when it goes out, doesn't follow the 95% one, and respects choices changed since. A provider moving its reset time doesn't repeat alerts, and "Fresh headroom" isn't sent for a reset days ago.
- Your Mac deletes old alert records from iCloud too, and "Delete Tokenroom Data from iCloud" says when it couldn't.

### Pace, history, and forecasts
- A change in a balance or spend reaches the iPhone and Watch without waiting for the half-hourly update, and the Mac's run-out includes its newest reading and goes out once it moves an hour.
- A banked reset used early is marked on the week's chart (and a plan change mid-week isn't), a month's projection stops at the month's end, a small refund isn't a top-up, and a limit reached without a reset time ranks first.

### News
- Posts from different products with the same title stay separate. A feed past its size limit stops downloading there and says it couldn't be read, and a failed check waits an hour. New feeds and labs start on, turning News on doesn't mark everything new, and links open web pages only.

### Privacy
- PRIVACY.md says which providers are read through documented APIs, how the Watch gets its readings, when a file is copied, and everything the iPhone keeps. The release's checksum file names the zip without a local path.

## 2.0.0 — 2026-09-25

Headroom is now **Tokenroom**, on the Mac and, new, on iPhone and Apple Watch. On first launch Tokenroom brings over Headroom’s settings and last readings, and offers to quit Headroom.

A new icon: a “T” made of two usage meters, white on orange. On iPhone, Apple Watch, and macOS 26 or later it's drawn in Liquid Glass, with dark, tinted, and clear looks.

### iPhone and Apple Watch
- **Tokenroom for iPhone** shows your Mac's readings through your own iCloud, and reads coding plans, pay-as-you-go balances, and organization spend itself with keys you add there. Keys stay in the iPhone's Keychain.
- **Next up**: the most pressing limit, with its pace, a live countdown to the reset, and Follow on Lock Screen. Chips below it count banked resets, new models, and updates.
- **Widgets** for the Home Screen and Lock Screen, with countdowns that tick without reloads, and a refresh button.
- **Live Activity** that follows a session, or a nearly spent week, on the Lock Screen and in the Dynamic Island until it resets. Start it from the app, Control Center, the Action button, or Siri.
- **Apple Watch** app, complications, and a Smart Stack widget for a limit near its reset or past 80%. The Watch reads iCloud directly, so it works with the iPhone away.
- **Sample data** to look around first.

### Pace, history, and forecasts
- A tick on every meter marks an even pace; "Ahead of pace · runs out Sat 11:37" shows when you'd hit a limit before it resets. The Mac measures pace from its frequent readings and sends it along, so the iPhone and Watch show the same forecast.
- A week of hourly history for every window, with the resets marked.
- Balances say how many days they last at this week's rate; organization spend says where the month is heading.

### Alerts
- At 80% and 95%, when a window that reached 80% resets, when a banked reset arrives or is about to expire, and when a balance or budget runs low. They go to your iPhone through iCloud once per event, however many Macs see it, and still once when your iPhone reads the same provider with its own key.
- Quiet hours hold the alerts that can wait until morning; 95% and a banked reset about to expire come through.
- Alert choices are shared: change them on the Mac (Settings › Alerts) or the iPhone, and both follow. The iPhone only gets notified for the kinds you turned on.
- An alert iCloud didn't take is tried again, instead of lost.

### News
- New models from the labs you follow, from OpenRouter's public list, and official changelogs and blogs from Claude Code, Codex and ChatGPT, Gemini and Antigravity, GitHub Copilot, Cursor, Devin, Z.ai, Kimi Code, MiniMax, and OpenRouter.
- On the Mac it's off until you turn it on, and opens in its own window.

### New providers
- **GitHub Copilot**, with the login Copilot’s editor extensions or the gh CLI already keep, or a fine-grained token for GitHub's billing API, which also works on iPhone. Copilot counts AI credits, GitHub's name for premium requests since June.
- **Antigravity**, through `agy` 1.1.11 or later.
- **Devin** (formerly Windsurf).
- **Coding plans:** Z.ai, Kimi Code, MiniMax, and OpenCode Go. Tokenroom uses the key Claude Code, the kimi CLI, or OpenCode already has, or one you add.
- **Pay as you go:** OpenRouter, DeepSeek, Moonshot, and Vercel AI Gateway, with an API key you add. A reference amount, in the balance's own currency, turns a balance into a meter.
- **Organization billing:** this month’s OpenAI, Anthropic, and xAI spend with an admin or management key, against a monthly budget. These never turn on by themselves, and an xAI key that can also change billing or keys gets a warning.

API keys stay in the Mac’s Keychain, in the data-protection keychain on signed builds; only the last four characters are shown.

### Richer readings
- Codex: plan, credits, spend limit, named limits, and banked resets.
- Claude: per-model caps and extra usage. An optional Claude Code status-line bridge keeps Claude’s meters current when the direct read can’t; a fresh status-line reading saves a call, and the other windows stay when the direct read fails. It edits only the status line in `~/.claude/settings.json`, keeping the rest of the file as you wrote it, and points out projects whose own status line replaces it.
- Cursor 3.9 and later: the login in the Keychain comes first. Grok: your plan’s name.

### Mac popover and settings
- Click a provider for every window, a week of history, pace, forecasts, and banked resets. With more than five providers connected, each takes one line.
- A footer strip counts banked resets, new models, and updates.
- Settings has General, Providers (connected, detected on this Mac, available, and organization billing), API Keys, Alerts, News, Menu Bar, and iPhone & Watch tabs.
- Any provider can be left out of the menu bar, and the **Highest** style shows only the most-used meter.
- Providers read from their apps' own endpoints are labeled unofficial.

### Changes
- Tokenroom only reads other tools’ sessions. It no longer refreshes Claude or Grok tokens or writes them back, so it can’t break a Claude Code or Grok CLI session. An expired session keeps its last reading, faded, for up to a day, even across a relaunch.
- Providers that answer “too many requests” are left alone until their Retry-After passes. Spacing between checks counts from the last attempt, so failures don't bring the next call closer.
- Balances read "$12.40 left" everywhere.
- Grok Bot off a Cursor plan says so instead of asking you to sign in.
- Requests identify themselves as Tokenroom, except where a provider only answers its own client (Claude, Devin).

### Fixes
- The app could freeze while waiting on the Keychain during Claude sign-in.
- Keychain, file, and database reads no longer run on the main thread, including the check for new providers at launch.
- Turning Grok Bot off now survives a relaunch, and turning every provider off stays off.
- A damaged cache entry no longer wipes the other readings.
- “Last good reading” shows when the reading was last confirmed, not when it first appeared.
- A failed Xcode build no longer installs anything. The Command Line Tools build works again and reports the right version.

## 1.2.2 — 2026-09-23

### Fixes
- Claude Sign In no longer asks you to install Claude when the `claude` shim is missing. Headroom uses the newest installed CLI under `~/.local/share/claude/versions` or Claude Desktop’s bundled `claude`.
- Claude login is also read from Keychain items named `Claude Code-credentials-…`, not only the unsuffixed item.

## 1.2.1 — 2026-09-12

### Fixes
- Claude Sign In no longer treats a dead Keychain session as logged in. If the refresh token is expired, Headroom runs `claude auth logout` then `claude auth login` and waits for new tokens.
- OAuth/network timeouts stay as unreachable (last good reading) instead of locking the extra in Session expired.
- A forced refresh after sign-in is not swallowed by an in-flight timed-out fetch.

## 1.2 — 2026-09-12

### Menu bar
- Meters are 8.05×18 pt rounded rectangles (soft corners, not pills). Used fill sits 1.2 pt inside the outline.
- Percents are whole numbers (`55%`, not `55.2%`).
- Menu-bar fill is one color by used %: light blue under 50%, yellow under 75%, orange under 90%, red at 90%+.
- The popover still uses the light-blue → yellow → orange → red gradient.

## 1.1 — 2026-09-11

### Menu bar
- Meters are iStat-style vertical capsules (5×18 pt, 1 pt outline). Fill is used % of the inner track, from the bottom.
- Icons are 16.4 pt. Grok and GPT marks are vectors; the Grok slash is the full even-odd logo, not a cropped PNG.
- Percents stay whole numbers when that is accurate, otherwise one decimal (for example `13.6%`).
- Glyphs, percents, and bars share a 20 pt row so marks are not clipped.

### Performance
- Unchanged usage no longer rewrites the extra or the snapshot cache.
- Opening the popover refreshes only if the last attempt is older than 45 seconds.
- Menu-bar drawing skips implicit animations.

### Fixes
- Grok Build glyph was missing half of the mark.
- Popover stays open on the first click and closes on a click outside.
- Settings opens a real window.

## 1.0 — 2026-09-09

First public source drop: menu-bar extra for Grok Build, Grok Bot, Claude, OpenAI, and Cursor. Sign in through the official CLIs or Cursor. MIT license. No Headroom server; credentials stay where those tools put them.
