# One free reduction, nothing faster, and Claude's banked resets: decision record (2026-12-08)

The owner asked for usage polling improved by 100x, the iPhone and Watch as close to real time as
possible, numbers as close to the provider's as possible, and 100x lighter resource use on every
platform. Midway the owner set the rule this record follows: **nothing here may cost the Mac, the
iPhone or the Watch more than before; it has to be lighter, faster and more reliable.**

**100x was not reached, and nothing got faster.** After the three November rounds
(`docs/usage-freshness-overhaul-20261128.md`) most of the path already reacts to events. Every
way found to show a number sooner costs a provider call, an iCloud send, an iCloud read or a
wakeup that isn't made today, and most ways found to do less show something later. Each was
built, reviewed by an agent that hadn't written it, and taken out (see "Tried and taken out").
One reduction is left. The one lever that could make the Mac both lighter and faster is a push to
the Mac, and it is the owner's decision (see "Not done"). Later the same day the owner asked for
Claude's banked resets to be read and alerted on; that is the second row below.

## What changed

| Device | Before | Now | Cost against before |
|---|---|---|---|
| Mac, looking for an iPhone that asks | A request to iCloud every 15 s, always (5 s while live). | Every 25 s until an iPhone has asked this Mac once; 15 s from then on, as before. | 40% fewer idle requests for a Mac no iPhone has ever asked; unchanged for every other Mac. |
| Mac, reading Claude | One usage call; banked resets not read. | The same call asks for banked resets too; they reach the cards, the iPhone, the Watch and the alerts as Codex's do. | No call added. New alerts for a Claude banked reset (it arrives, 48 h and 6 h before it expires), each one iCloud record and one push, and an iCloud send when the count or the next expiry changes. |

Apart from that second row, nothing changed in how the Mac checks providers or in what it sends
to iCloud. On the iPhone, the Watch and the Mac a Claude banked reset now shows where a Codex one
already did, drawn the same way; the iPhone and Mac detail screens give each expiry row its own
identity, so two resets ending at the same moment draw as two rows. Nothing else changed on the
iPhone, the Watch or the widgets.

## The numbers, and which are measured

Arithmetic from the constants, not measurements:

- **Idle iCloud requests.** 5,760 a day at 15 s becomes 3,456 a day at 25 s, for a Mac whose
  iCloud account holds no request record (no iPhone app, or one that never opened Usage).
- **The one price.** The first time an iPhone ever asks such a Mac, the Mac notices in up to 25 s
  where it took up to 15 (12.5 s on average where it took 7.5). Seeing the record ends the
  resting for good, so it happens once per Mac and iCloud account. A Mac that already has an
  iPhone pays it at most on its first look after updating, a new install or a reset of its
  preferences: the record is already in iCloud, and that look finds it.
- **Reliability is the same.** After a look that failed, a resting Mac looks again in 5 s, so the
  second look comes 30 s after the previous one, when it always did; after two failures in a row
  it is back at 15 s. The iPhone says "Your Mac isn't answering" 45 s after asking, and the time
  left for a failed read inside that is what it was. Counted from when the Mac starts looking,
  its nth look never comes sooner than it did before, so it never makes more of them; the 5 s
  look only ever follows a 25 s wait.

**Not measured:** anything on a real iPhone, Watch or Production iCloud. This Mac can't sign with
the team, and a development build must not be put on a device that carries the App Store build.

## What it still costs

- One yes/no in the Mac's preferences, written the first time a request record is seen. An
  iCloud account change removes it, and the next look that finds a record writes it again.
- The first ask ever is noticed up to 10 s later (above).

## Tried and taken out

Each of these was built and tested in this change, then removed because a fresh-context review
showed it adds work or shows something later:

- **A live loop on the Watch.** While open, the Watch asked the Mac through the iPhone and read
  iCloud every 5 to 10 s. It cost the Watch a request every few seconds, woke the iPhone in the
  background to write the request each minute, and put the Mac in its live mode (providers checked,
  iCloud read every 5 s for 10 minutes) on every opening.
- **A provider check up to once a minute while a coding tool is in use.** Up to ten times the
  timer's calls to Grok Build, and twice Claude's.
- **A check when the tool goes quiet that takes the timer's next slot.** Meant to add no call. It
  still did: the timer's tick drifts by the length of each check, so a check on use at the
  6-minute mark fell just outside the window in which the tick rests the provider, and Grok Build
  could be called twice per interval. A check on use that failed kept the cached reading and
  still took the slot, leaving up to 20 minutes between good readings. Each check on use also
  added a send to iCloud, a push and an iPhone read (up to 12 sends an hour where there were 6).
  Watching `~/.claude/projects` and `~/.grok/sessions` added a few callbacks a second while a
  tool streams, including on Macs where they could never lead to a check. Exact accounting could
  fix the first two; the sends and the wakeups come with the idea.
- **2-second iPhone reads after a change.** More reads than before whenever numbers change more
  often than every two minutes (18 a minute against 12 with a change every 60 s).
- **A 10-second iPhone read once nothing has changed for a minute.** Fewer reads, but a change
  whose push doesn't arrive would show up to 5 s later. Not kept without a trace from a real
  iPhone showing how often the push is missed.
- **Resting a Mac whose iPhone hasn't asked in a while** (3 days, then 30). It slowed the first
  ask after every such gap, not once, and wrote a date to the preferences every hour on exactly
  the Macs that never rest.
- **Spacing the Watch's complication reloads while its app is open** (one every 20 s, the held
  one sent on leaving). In an ordinary opening the iPhone's reply lands seconds after the iCloud
  read; held back, it reaches the complication only as the app leaves the front, so the face can
  show the older number for a moment where it showed the new one before. Whether a reload asked
  for at that moment is still outside WidgetKit's budget could not be checked without a Watch.

## Not done, and why

- **A push to the Mac instead of its poll.** It would remove almost all of the Mac's 5,760 idle
  requests a day and bring the wait for the Mac to notice an ask from up to 15 s to about the
  push's delay. The Mac's entitlements have no `aps-environment`. Reports on Apple's developer
  forums say CloudKit's silent pushes to Mac apps have been unreliable since macOS 14, and that
  subscriptions are merged on the server across apps that share a container, so the iPhone's
  visible alert subscription could start arriving on Macs
  ([816350](https://developer.apple.com/forums/thread/816350),
  [671087](https://developer.apple.com/forums/thread/671087),
  [801498](https://developer.apple.com/forums/thread/801498),
  [QA1917](https://developer.apple.com/library/archive/qa/qa1917/_index.html)). None of it could
  be verified here. It is the owner's decision: an entitlement, a Mac release, and a trace on a
  real Mac with the poll kept as the fallback until the trace says otherwise.
- **A slower look than 25 s for a Mac nobody has asked.** The look after a failed one has to come
  30 s after the one before it, as it always did; at 30 s of resting there is no room left for it.
- **No new interface.** Claude's banked resets use the screens Codex's already had.

## How it holds together

- `RelayPublisher.demandAsked` is one yes/no in the Mac's preferences (`liveDemandAsked`): whether
  a read of the request record ever found one. No date, no identifier, nothing in iCloud. A read
  that failed doesn't set it, and an iCloud account change clears it (`accountChanged`).
- `LiveResponder.pollInterval(at:asked:missedAfter:)` picks the cadence: 5 s live or recently
  live; after a look that failed or was skipped, 5 s if the wait before it was the 25 s one
  (`restingRetry`, which is `2 × idlePoll − restingPoll`) and 15 s after any other; otherwise
  15 s once an iPhone has asked and 25 s (`restingPoll`) until then. `QuotaStore.watchDemand`
  passes the wait it just took.

## Added with this change: Claude's banked resets

Asked for on 8 December 2026, after a Claude banked reset two days from expiry raised no alert.
Tokenroom read banked resets only from Codex, so the alerts for one arriving or about to expire
(48 hours and 6 hours before, the second through quiet hours) never saw Claude's.

- The Mac's one Claude usage call now asks for them (`ClaudeClient.usageURL`,
  `/api/oauth/usage?cedar_ember=1`) and `ClaudeParser` reads `cedar_ember.grants` into
  `QuotaSnapshot.banked`: resets left on grants that haven't ended, one expiry each. From there
  the existing cards, chips, relay and alerts apply unchanged, on the Mac, iPhone and Watch.
- No request was added: the block comes in the answer the Mac already fetched. `snapshots.json`
  on the Mac is rewritten when a Claude banked reset arrives, is used or lapses, as it is for any
  change in a reading.
- The response shape is from a payload published by another usage app
  (openusage issue 1291) and two more that read it (redline pull request 137, tokenmaxx pull
  request 33), all public on GitHub. **Not confirmed against the live endpoint from Tokenroom.**
  Claude Code 2.1.339 on this Mac asks `/api/oauth/usage?cedar_ember=1&skip_spend=1` and names
  `usable_now`, `starts_at`, `resets_total`, `next_grant_id` and `cooldown_until`; its strings
  also hold `resets_left_total` and `persistent_grants`, and neither confirm nor refute the
  per-grant `resets_left` and `ends_at` this parser reads. If those names differ live, no banked
  reset shows, no alert fires, nothing errors and the limits still read. One read by a signed
  build on a Mac whose Claude account holds a reset settles it; until then the feature is
  unproven.
- Anthropic sends the block only to a Claude Code User-Agent with a recent version. When the
  installed CLI's version can't be read, Tokenroom's User-Agent has none and no banked reset
  shows; the limits read as before.
- A paused grant counts while it has resets left: warning about one that can't be used right
  now was judged better than staying silent about one that expires.
- A status-line reading that merges with the last direct read keeps its banked resets, minus
  any that ended before the status line's time, for as long as direct calls fail (extra usage is
  dropped after 30 minutes; a reset about to expire is the thing not to lose). One used in
  Claude Code meanwhile keeps showing until the next direct read, and if direct calls fail all
  the way to its 48-hour or 6-hour mark it raises "expires soon" though it is gone. A false
  warning was judged better than a missed one.
- **Known limit, not fixed.** A status-line reading with no direct read behind it (after a
  launch or a login change, while the direct call fails) carries no banked resets, and neither
  does a direct read Anthropic answers as ineligible (the CLI's version unreadable at that
  check, say). The alert rule reads either as none. The next good read can then raise "banked
  reset available" again:
  when the count changed since the last such alert, or more than 14 days after it (the alert
  memory). "Expires soon" can't repeat, its ID is fixed by the expiry. Telling "unknown" from
  "none" needs a new field in the reading; found by this change's review.
- `TokenroomTests/ClaudeTests`: seven tests (the published grant, counting and dates, no block
  or an ineligible one, the status line keeping the reset, keeping it past 30 minutes, one that
  ends before the status line's time, and the address asked).

## Evidence

- `TokenroomTests/RealtimeUsageTests` (4 tests): the cadence, the yes/no kept across launches
  and cleared with the account, the Mac's loop through resting, a failed read and the first
  request record, and an account change between looks.
- Runs on 8 December 2026 on this change's final code:
  - `./scripts/typecheck-shared.sh`: macOS, iOS and watchOS typecheck.
  - Mac tests (`-scheme Tokenroom`, ad hoc signing): 1,355 run, 0 failed, 1 skipped (it needs a
    throwaway volume to fill). An earlier full run the same day had one failure, the test in the
    note below.
  - `-scheme TokenroomMobile` for the simulator (iPhone app, widgets, Watch app, complications):
    builds.
  - iPhone tests on a disposable iPhone 18 Pro simulator: 77 run, 1 failed.
    `UsageCloseToLimitTests.testShowMoreMovesTheFifthRunOutFromItsTileToItsRowInTheAccessibilityTree`
    fails the same way on the commit before this change on that simulator (the hosted screen
    vends no accessibility elements there). The only iPhone code changed is the identity of the
    expiry rows in `ProviderDetailView`.
  - `TOKENROOM_SKIP_INSTALL=1 TOKENROOM_FORCE_SWIFTC=1 ./scripts/build.sh`: builds.

Made rarer on the way, not fixed: `UsageActivityTests.testCodingOnTheMacReachesICloudInSecondsWhileTheIPhoneWatches`
failed about one run in six on this machine, at the same rate on the commit before this change
(5 of 30 runs each). It wrote its file before the FSEvents stream was live. With a 150 ms wait
before the write (the two other tests that start a real stream wait 80 ms), its assertions
unchanged, it failed once in about 75 runs, and once more in one of this change's three last
full runs of the suite. The remaining failure has no known cause.
