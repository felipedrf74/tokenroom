# Hill climb (December 2026)

A run of small changes to the Mac, iPhone, widgets, Watch and News. Each change was measured against a frozen harness and kept only if it helped. This page has what a later change needs to know. [Mac refresh and resource use](mac-refresh-20261223.md) has the refresh work in full.

## What was measured

**Refresh and wakeups.** A simulator runs the real sources on a fake clock for a day, in eight scenarios with 4 or 19 providers. A private copy with outages gave the recovery times. Neither reads a login or a network.

| Simulated | Before | After |
| --- | ---: | ---: |
| Mac wakeups in a day | 13,390 to 28,284 | 9,073 to 17,726 (28% to 41% fewer) |
| Providers back after an outage, median | 322.5 s | 2.5 s |
| iCloud back after an outage, median | 378.6 s | 3.0 s |
| First send after an iCloud sign-in | 422.7 s | 1.1 s |
| Usage redraws in an idle minute, iPhone with a live Mac | 19 | 1 |

**News and Skills.** The corpus was captured once, on 23 December 2026. News has six conditions: two readers (one who follows everything, one with Claude, Codex and Cursor) at three times. AI labelers graded items from 0 to 3. A second one graded 220 of them blind, and a third pass covered 242. The score is nDCG@10, where 1 is the best order the labels allow.

| Set | Before | After |
| --- | ---: | ---: |
| News, development | 0.370 | 0.654 |
| Skills, development | 0.302 | 0.836 |
| News, holdout (second use) | 0.290 | 0.609 |
| Skills, holdout (second use) | 0.318 | 0.603 |

Limits of these numbers:

- The holdout was used twice, and AI graded it. The first use gave 0.623 for News and 0.603 for Skills; the table has the second, on the final code. Nothing was changed after it. News rules were tuned on the development set, so expect the holdout figures on new stories.
- News development was 0.682 after the last prune. It is 0.654 on the final code. The changes in between made Today more truthful and steadier (true reasons, sibling models, incidents dated by their last update); nobody measured which of them cost the difference.
- Random orders vary by about 0.04 for News and 0.10 to 0.12 for Skills. Smaller differences mean little.
- The conditions overlap, the labels are not from readers, open outages were not tested, and the four new feeds are not in the corpus. Skills has one list, from ClawHub, whose popularity counts can be gamed.

**Design.** Screens were scored from sample-data screenshots by whoever changed them. Those scores helped choose between drafts and prove nothing.

## Decisions to keep

- **Order holds still** (`UsageOrder`, `NewsTodayPlan`). Rows that re-rank with each reading move under a finger. Ranking happens again on a new visit or an explicit refresh. On the iPhone only a plan that reaches its limit moves.
- **Unknown names show as "Other"** (`PublicUsageName`). A provider can put an account, project or key name where a model name belongs, and these rows go to disk and iCloud. Don't let an unknown name through because it looks harmless.
- **Some Grok answers are refused.** Grok leaves its percent out at 0%, so a missing percent means 0% only when nothing else in the answer shows use. Otherwise it is a parse error and the last reading stays. A false 0% promises room that isn't there. The same rule holds for the other parsers: an unknown shape fails.
- **Widgets cap their text size**, at `.xLarge` on the Home Screen and `.xxxLarge` on the Lock Screen. Above that, names and figures are cut.
- **News may show sibling models.** Each lab's first model of the day comes first, then its siblings. A pair left unfolded costs a row; a wrong fold hides a model. For the same reason, don't add words to the model matching to catch one more case.
- **Reasons are stricter than ranking.** Ranking may use a weak signal. The line under a story may only say what is true of it.
- **Only Codex and Grok Build keep a wait across a relaunch.** Telling whether another provider's login changed would need one more Keychain read.
- **Waits use `TimeLimit`.** A cancelled `Task.sleep` still wakes the Mac when it would have fired.

## Tried and dropped

- Refresh: keeping or batching the presentation timer (out of step with the checks, or no gain), and holding every widget reload for a full minute (widgets fell behind; one that is five minutes behind now goes at once).
- News: matching by title similarity, a bonus for wide coverage, merging on links in the body (it joined different stories), and every rule whose removal cost less than 0.01. That took the code from 2,111 to 1,003 lines at that point.
- Skills: rewards for clear summaries, recent updates and 24-hour installs, and penalties for other agents or scripts.
- Screens: never-read plans under Ready to use, a sparkline in each Orbit row, two limit lines on expired rows, three-line tile names, and a News search bar that is always open on the iPhone.

## Known to be imperfect

- Recognising a model name still depends on lists of families and tiers. A new family shows as "Other" until News has its name or the list grows. Widgets and the Watch have no News list, so they say "Other" more often.
- Skills keeps its categories and tool names in hand-made lists.
- The simulator has no push delivery, background grants, SwiftUI drawing or energy.
- `scripts/bench-usage-board.sh` stops with MISMATCH, because its built-in copy of the old code no longer agrees with the new rules.

## Only a signed build on real devices can confirm

- The network notice after a real wake or VPN change, the iCloud account notice, and iCloud's own errors.
- Push delivery, background refresh, and when iOS and watchOS really reload widgets and complications.
- The exchange between a real iPhone and Watch, and Live Activities and the Dynamic Island on hardware.
- The right-click menu, ⌘W and the other shortcuts in a real session, and VoiceOver.
- Energy use.
