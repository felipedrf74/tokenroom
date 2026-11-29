# Usage that can't freeze: decision record (2026-11-28)

Five changes since 7 November (#61, #66, #69, #73, #74) each fixed one stage of the path from a
provider to a screen. Usage still looked frozen at times. This change attacks the premise they
shared: that a correct stage makes a correct screen, and that a collector's `checkedAt` alone says
how current a screen is. No round had watched a reading travel to a screen, and none could say
which stage was stuck.

## How it was decided

A council of two seats, both at high effort, as the owner asked: GPT-6.2 Astra (Codex) and Claude
Opus 5.5. Each wrote a root-cause map and a design blind. A debate pass then challenged both
positions and scored one combined plan (7/10 from each). Both seats' required changes were folded
in before any code was written. The moderator verified every cited fact in the code first.

## What froze, and where

| Path | What the user saw | Fix |
|---|---|---|
| The Usage tab redrew on a 60-second clock counted from launch. A reading that crossed an hour, or a window that reset, between two ticks kept its old look for up to a minute, and a refresh in between could hide the stale state entirely (seen in the Simulator: Claude stale at 20 s, never drawn). | A number shown as current past its limit. | `PresentationSchedule` redraws at every boundary (aging, stale, reset, expiry) and at least every minute. The Watch app uses it too. |
| The header said "checked 2m ago" from the newest reading while another tile was 59 minutes old; tiles showed their age only when readings came from more than one place. | An old tile under a header that said everything was current. | The header dates from the oldest live reading and keeps "· N stale". Every tile shows its own age. |
| One live limit, an hour, for everything. | A 58-minute-old session meter looked exactly like a 1-minute-old one. | A neutral aging tier from `max(15 min, 2 × the provider's check spacing)`, with a clock mark and its age. Stale stays at an hour, so alerts and merge ranking don't change. |
| Every stale reading said "Last successful check …". | No way to tell a sleeping Mac from a failing provider. | A tile whose collector's last update is over an hour old says "Your Mac hasn't sent anything since 3h ago." only when this iPhone read iCloud after that hour had passed; otherwise it says what it knows: "Last update from your Mac reached this iPhone 2h ago." Other causes keep the provider's own message. Settings shows the last iCloud read, send and background refresh, with the last time each worked. |
| From the background, widgets reloaded only on a band change (80/95/100), a state, or a reset hour. | 42% to 61% stayed 42% on the Home Screen for up to an hour. | Any drawn change reloads, at most every 10 minutes and only while fewer than 24 builds were made that day, from the same `WidgetReloadLog` count, so the reloads scheduled before a reading goes stale keep their room. A change that can't go out stays pending. |
| Widget and complication timelines kept the first 31 boundaries of every provider. | A pinned provider's own stale or reset moment could be cut by others'. | `boundaryEntries` keeps the boundaries of the providers each widget draws first, at each date it keeps, then fills with the rest. |
| The app and the widget each wrote the whole `readings.json`, with no lock. | A widget that started from 42% and finished after the app saved 84% put 42% back. | `PhoneCacheAccess.commit` reads the file again under a lock beside it (`flock`, non-blocking, 0.3 s at most, no `await` inside), merges with the existing source reconciliation, checks the account generation, and returns what it committed. Ordering uses the real clock, not the writer's start time, so a widget that began before the app's newer read can't win membership on a tie, and this iPhone's own source is merged provider by provider, so a widget's newer key reading survives the app's later envelope while a removed key stays removed. The app shows and hands to the Live Activity and the Watch what was committed; when the account changed under it, it shows nothing from that pass; when the lock is busy, it shows what is saved merged with the pass. The commit runs inside a background-task assertion. |
| A read by name in which every record failed returned an empty result. The widget took it as a read, kept the old readings and stamped `cloudReadAt = now`. A read in which some records failed counted as a good one everywhere. | Old readings marked as just confirmed, and the next read put off. | `SourceRead.failed` records per-record failures. An empty read is a failure on the iPhone, widget and Watch. A partial read adopts what it found but never stamps `cloudReadAt` or records a good iCloud read, and the widget retries soon; on the Watch it keeps the cache's old save date, so the next timeline reads again. |

## Live on demand (second round, 29 November)

The owner judged the first round not enough: it made a number's age honest but didn't bring a newer number any sooner. Nothing on the iPhone could ask the Mac for a reading. The Mac checked on its own timer (10 minutes by default) and the iPhone re-read iCloud every 2 minutes, so a number on screen was typically about 5 minutes old and could be over 12.

Now opening Usage asks the Mac directly:

- The iPhone writes one `Prefs` record, `demand-live`, holding its random relay source ID with `requestedAt` and `until` (now + 150 s). It renews the record every 60 s while Usage is on screen with the app in front, for up to 10 minutes per opening. Pulling to refresh asks again. Viewers are kept per device and merged on conflict, so two iPhones don't cancel each other. The record has no schema change, holds no personal data, is written through the zone-deletion gate, and is skipped by older readers.
- A Mac that can answer says so in its envelope (`live.answers`). The iPhone asks only such a Mac. An older Mac is named at once ("Update Tokenroom on your Mac to see usage live here").
- The Mac reads the record by ID every 15 s, and every 5 s while someone is watching.
  - It never creates the zone and never reads while sync is off or while iCloud has asked it to wait. A throttled read holds the sender back too.
  - On a new request it sends at once, saying whom it served. It then checks the providers not checked in the last 60 s, and each provider's spacing and Retry-After still apply.
  - While someone watches, it checks every 120 s.
  - It sends each provider as it lands, 2 s apart at most, so a slow provider doesn't hold the others back. These sends still wait out iCloud's Retry-After.
  - It keeps an App Nap activity only while live.
- The iPhone reads the Macs by name outside the refresh queue:
  - every 3 s for 45 s after asking, then every 10 s;
  - the header says "Live from Mac · updated just now" once answered;
  - after 45 s with no answer, it says "Your Mac isn't answering" with the reason it may be, instead of waiting an hour to call a reading stale.

Measured on an iPhone 18 Pro Simulator (iOS 27) against a scripted Mac that answers 4 s after a request, with a quick provider at 6 s and a slow one at 10 s (`LiveUsageJourneyTests`):

| Step | Seconds after launch |
|---|---|
| Saved readings shown | 3.4 |
| Mac answered | 8.7 |
| First new number | 8.9 |
| Every number new | 14.8 |
| Old Mac named | 3.4 |
| Silent Mac named | 49.7 |

Before this round the same open showed the Mac's last numbers until its next timer check: on average 5 minutes, up to 10, plus up to 2 minutes for the iPhone's next read. A Mac's real time to answer adds its poll wait (0–15 s, 7.5 s on average) and its providers' own response times. Providers with spacing (Claude and Antigravity 5 minutes, Anthropic API 15) answer with their last check and its age.

The Simulator proves the iPhone's side against a scripted Mac. It does not prove timing between a real signed Mac and iPhone, CloudKit throttling in Production, or App Nap on a Mac with no windows open.

Council for this round, both seats at high effort:

| Round | gpt-6.2-astra | claude-opus-5-5 |
|---|---|---|
| Design | 5 | 6 |
| Code | 5 | 6 |
| Fixes (third and last round) | 7 | 7 |

The eight blocking findings from the code round, and the three from the last round, are fixed, each with a test. The last round's three: releasing a request tolerates the half-second that a date can lose on its way through iCloud; a send already built when the Mac's Apple Account changes goes out without its viewers; the longest wait iCloud asked for holds across overlapping operations on both devices, the iPhone keeping the live path's wait apart from the ordinary read's. Both seats said the approach should stay. The code round's eight:

1. An account switch on the Mac clears whom it answered.
2. The iPhone waits out iCloud's Retry-After before asking or reading again, and a live read never clears that wait.
3. A send that lands later can't erase a wait iCloud asked for meanwhile.
4. "Live" requires the Mac's answer to be current, and the header dates from the providers' own checks.
5. Releasing a request removes only that opening's request.
6. A full read that started earlier can't take back a number read live.
7. While someone watches, the Mac re-sends its answer even when no provider is due. Without this, a Mac with only Claude, resting between checks, would look silent.
8. A dropped connection on the Mac's look skips that look instead of holding all sending for 5 minutes.

Also done:
- When the iPhone itself can't reach iCloud, it says so instead of blaming the Mac.
- The Mac keeps the 5 s look for 10 minutes after a view ends.
- While live, a provider with spacing says when it can next be checked ("next check in 3m").

What the measurements don't say:
- The 8.5 s "Mac answered" is the acknowledgement, which carries the readings the Mac already had.
- Providers with spacing gain little from live. Claude's number moves only when its 5 minutes are up, and the tile says when that is.
- The scripted Mac has no poll wait, App Nap, CloudKit transport or provider calls. A real Mac adds about 7.5 s on average for the look, plus the providers' own time. One estimate puts a real first new number at 12 to 25 s; that is unmeasured.
- Each Mac looks about 5,760 times a day when idle.
- Every Mac send fires the Source subscription's silent push to every iPhone. While live, that can be one push every 2 s, and its effect on iOS's push budget isn't measured.

Not done, by choice: Mac push. A `CKQuerySubscription` on the demand record would cut the Mac's 0–15 s wait to about a second, but it needs `aps-environment` and a provisioning change on the Developer ID Mac app, which is the owner's call. The 15 s poll ships now and stays as the fallback.

## Event-driven collection on the Mac (third round, 29 November)

The owner asked for another approach, looking at how other tools present LLM usage. What they do:
- [CodexBar](https://github.com/steipete/CodexBar) prefers the Codex app-server's rate-limit RPC and falls back to `codex /status`.
- T3 Code's usage display ([pingdotgg/t3code#1732](https://github.com/pingdotgg/t3code/pull/1732), open) reads Codex's subscription windows and drives Claude's `/usage` in a terminal.
- Both poll.
- The fast signals are the ones the tools write themselves on every turn:
  - Codex's app-server sends `account/rateLimits/updated` whenever limits change ([openai/codex#5477](https://forge.lthn.ai/core/core-agent-ide/commit/8ae394907203e249dc355b3670ed5c697608c481)).
  - Codex writes the same `rate_limits` into each session's `token_count` events under `~/.codex/sessions`.
  - Claude Code passes `rate_limits` (5-hour and 7-day) to its status line after every response ([docs](https://code.claude.com/docs/en/statusline)). Tokenroom's opt-in status-line bridge already saves it, but the Mac only read it at its 10-minute check.

Usage changes only when someone uses a tool, so the Mac now listens for that instead of waiting for its timer.
- **What it watches.** `UsageActivityWatcher` watches the bridge folder and `~/.codex/sessions` with FSEvents, at 0.3 s latency. If the sessions folder doesn't exist it watches `~/.codex`. It reports only which provider's files changed.
- **What a change triggers.** Each provider has its own queue. Events are batched for 1 s, then `QuotaStore.noteActivity` checks only that provider. A check for one provider no longer counts as everyone's check: the timer and the popover still check every provider, and a timer check that finds a partial check running queues a full one behind it.
  - Claude reads the bridge locally while its API is resting (5-minute spacing), so a Claude turn is reflected without a call.
  - A Codex turn is read from the session itself (`CodexSessionReader`). It reads the file FSEvents reported, falling back to the newest session, so a conversation resumed from an earlier day counts. It reads the last 256 KB in memory and keeps only the last `token_count` event's `rate_limits`; prompts and code are never kept, logged or cached. The reading is used only when all of these hold:
    - the session's `creator_account_id` is the account in Codex's `auth.json`, and the API check it builds on was made with that same account. After an account switch, OpenAI is asked first;
    - it is newer than the last check and no more than 15 minutes old;
    - its `limit_id` is `codex` and it names a plan that matches the API's;
    - it updates only the windows it reports (week, session). The reading's time becomes the check time only when it covers every window the API reported. An account with a code-review or extra window still gets its turns' numbers, but nothing looks more recently checked than the last full check.

    While such a session is live, OpenAI's API is called only to reconcile, at most every 5 minutes. A prompt written ahead of the turn's limits waits for them instead of calling the API, and a completed turn is read at once even while the API is resting. Without a usable session reading, the API is called at most every 30 s (`activityFloor`), and the last change gets its check when those 30 s are up.
  - Retry-After and spacing still apply.
- **What happens next.** The usual share follows. While an iPhone watches, it goes out within 2 s. For 10 minutes after any activity, a changed number goes out a minute after the last send (`RelayPublishPolicy.activityInterval`) instead of 5. An idle Mac keeps its 5 minutes and the 9-minute heartbeat, so writes grow only with coding: at most 60 an hour. The menu bar is current at once either way.
- **What changes when nothing changes:** nothing. The folder watched for a provider that isn't there yet is the nearest folder that is, filtered to the target path, but never the home folder. Each full check reconsiders the folders, so turning on the status-line bridge or installing Codex later needs no relaunch.

Measured on this Mac with real FSEvents, three runs, `UsageActivityTests`:
- a Codex session write was noticed in 0.010–0.011 s;
- a write to the Claude bridge was noticed in 0.288–0.289 s;
- from the write to the send call, with an iPhone watching, took 0.326–0.343 s, with the batching shortened to 0.3 s for the test (1 s in the app). The send went to an in-memory stand-in for iCloud, so CloudKit's own write and push time is not in this number.

With this, an iPhone that is watching gets each coding turn in about a second plus CloudKit and push delivery. Asking on open gets numbers that are already current, Claude's included, instead of numbers waiting on a provider call.

Owner decisions this round doesn't take:
- Mac push, or iCloud key-value change notifications, to cut the Mac's 0–15 s look. Both need entitlement and provisioning changes, which can stop a Developer ID app from launching if the profile doesn't carry them.

Council for this approach, both seats at high effort:

| Round | gpt-6.2-astra | claude-opus-5-5 |
|---|---|---|
| Architecture | 7 | 6 |
| Fixes | 7 | 8 |
| Final fixes | 7 | 8.5 |

Every finding from both rounds is fixed, each with a test:
- a provider's own check no longer stands in for everyone's;
- folders created after launch are watched;
- each provider has its own queue;
- a session is read only for the right account, the file that changed, and full window coverage;
- a completed turn wakes the reader at once, and a change noticed during a read gets a pass of its own, with every changed file kept, not only the last;
- a prompt ahead of the limits makes no API call.

## Measured end to end on real iCloud (29 November)

A team-signed Debug Mac build and the iPhone app on an iPhone 18 Pro Simulator (iOS 27) signed into the owner's Apple Account both used the Development CloudKit environment. The installed Mac app was quit for the test, so only one copy renewed logins. Real `codex exec` turns generated the usage. `TokenroomUISnapshots/RealRelayTimingTests` recorded each change on screen; it is skipped unless `TOKENROOM_REAL_RELAY_SECONDS` is set. In Debug builds each tile's accessibility value carries its check time. The Simulator shares the Mac's clock, so the turn's own `token_count` timestamp, the Mac's "relay sent" log line and the iPhone's screen are on one clock.

Run 3, six turns:

| Step | Median | Max |
|---|---|---|
| Codex turn → Mac sends to iCloud | 1.6 s | 2.0 s |
| Codex turn → the iPhone shows the new check | 5.4 s | 6.4 s |
| Open the app → first numbers from iCloud | 4.1 s | |
| Open the app → "Live from Mac" | 15.6 s | |
| Mac quit → "Your Mac isn't answering" | 72 s | |

Before this change, a turn reached the iPhone only after the Mac's next 10-minute check and the iPhone's next 2-minute read. That is about 6 minutes on average and up to 12, computed from the code's intervals, not measured; an installed Production build can't share a CloudKit environment with these builds. Against that, the median is about 65 times faster, and the worst case about 110 times.

What the real runs changed:
- A system alert, the first launch's notification prompt, made the app inactive and held live mode for 2.5 minutes. Live now runs unless the app is in the background.
- A Mac that quit still looked live for up to 150 s. Live now also needs the Mac to have sent within 90 s.
- Each new `codex exec` session, with no limits yet, made an API call. The reader now also looks at the three newest sessions to see that Codex is live.
- While live, the iPhone reads every 5 s. No CloudKit push was seen reaching the Simulator, so this read is what brings each turn. On a device, push may make it faster; that is unmeasured.

Not covered: Claude (its status-line bridge isn't installed on this Mac), Production CloudKit, a physical iPhone's background push budget, widgets.

## Not changed

- No CloudKit schema, record type or field; no server; nothing the Mac writes.
- Alerts, merge ranking and pace still read `state == "stale"` set in memory by `ReadingFreshness.present`.
- The zone read, the read by name and the direct read all stay. Deleting the zone read needs a device trace showing the query is never refused in Production.

## Follow-ups the council recommended

1. One shared Source reader for the iPhone, widgets and Watch, then delete `RelaySourceRefresh` and the zone read after device proof.
2. An `attempt` field in the payload (rate-limited, offline, signed out) so a tile can name a provider failing on the Mac, and moving the 9-minute heartbeat off `Source` so pushes mean "the numbers changed". Both need a Mac release.
3. An APNs sender for widget and Live Activity pushes: the only way past WidgetKit's budget. Owner decision.

Pre-existing, not changed here: a Watch complication captures its disk cache before awaiting iCloud and can merge against that earlier copy while the Watch app saves a newer handover (`RelayReadings.cache`); the Smart Stack's Resets Soon entry is built once at `.now`; a widget's "Stale · checked 1h ago" advances only at its next entry.

## Evidence

- `TokenroomUISnapshots/UsageFreshnessJourneyTests` drives the real app on an iPhone 18 Pro Simulator (iOS 27) through `-TokenroomUsageScenario` (debug builds only, isolated defaults and folder, no iCloud container, inert Keychain and platform effects, and the inert app shell: isolated News, no background task, no Follow, so nothing reaches the user's data). In one launch: Claude is aging at 59 minutes, turns stale on its own at 1 hour beside a current OpenAI reading, OpenAI's 5-hour window shows "Reset · awaiting reading" at its reset, and Claude comes back current at 48% when a newer reading is in iCloud. A second scenario names a silent Mac; a third recovers from an iCloud outage without a relaunch.
- `TokenroomTests/UsageFreshnessTests`: every provider at random ages is never current past its limit and always carries its age; the presentation schedule draws every boundary and never shows a different tier or reset state between two redraws; a drawn provider keeps its boundaries; an older writer finishing last can't roll the cache back; a held lock costs a writer at most its short wait; a move within one band reloads widgets, coalesced and within the allowance, and stays pending when the allowance is spent; an unchanged percentage still renews after 45 minutes.
- Not provable in a Simulator: real push delivery, WidgetKit's budget on a device, a paired Watch, and Production CloudKit.
