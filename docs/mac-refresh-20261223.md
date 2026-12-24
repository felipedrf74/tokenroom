# Mac refresh and resource use (23 December 2026)

What changed in how the Mac app checks providers, sends to iCloud and rests, and what each change measured. Two simulators run the real sources on a fake clock for a day: the frozen one, which compares cost and reading age, and a private copy with outages for the recovery times. Neither reads a login or reaches a network.

## Recovering

- **A provider is judged by its own calls.** Before, one server's answer during a check stopped the offline retry for the others. `TokenroomHTTP.Reach` now belongs to one check.
- **The network coming back starts the check.** `NetworkWatcher` (an `NWPathMonitor`) tells `QuotaStore.networkReturned`, which waits 2 seconds, joins repeated notices, and checks only the providers that never got out, at most every 15 seconds. Spacing and Retry-After hold. The 45-second retry stays for a network that returns without a notice.
- **iCloud is tried again in seconds.** A lost connection or a timeout waits 15 seconds, doubling to five minutes. A Retry-After from iCloud is kept as given and counted from the answer, not from when the Mac asked. The first notice of the network's return tries iCloud at once. After that, only a provider that was cut off and got out again ends the wait, and only a send that lands resets the doubling. A network that came and went for ten minutes made 41 tries before and makes 6 now, and no longer re-arms the 45-second retry.
- **A new iCloud account starts clean.** Everything said of the previous account is dropped: its wait, its failure, its count of lost connections, "no account" and "storage full". An answer meant for that account is ignored, a success too. The notice also comes when nothing changed, so a wait iCloud asked for is put aside with the account it was for, and holds again if iCloud says it is still that account. An account that "could not be determined" is asked again in 15 seconds. An account changed while the Mac sleeps gets the readings on wake.
- **Sleep and wake start over.** Nothing is asked of a provider or sent to iCloud while the Mac sleeps, and a send in progress stops before its next request. A wake forgets a wait that was for the network, so the first check after it sends at once. A wait iCloud asked for still holds. A network that returned during the sleep counts as returned at the wake, so a first check that comes too soon is repeated 2 seconds later. `Connectivity` and `ICloudLink` hold this state, and each event changes the whole value.
- **Sleep ends by itself.** The wake notice can be lost, or "will sleep" can come without a sleep. Anything only an awake Mac does also ends it: the screen waking, the session becoming active, a click or key in Tokenroom, opening the popover, Refresh, a new login or a changed setting. Failing all of those, a timer that counts only awake time looks every two minutes, and if the Mac hasn't slept since the last look, it is awake. A refresh the user asks for is never dropped.
- **A failure says what comes next.** `RelayPublisher.State.failed` carries when it is tried again, and the other troubles say what to do. `ICloudLink` holds one trouble at a time, so a wait that ends takes its message with it. A wait iCloud asked for is kept beside it: a lost connection, a wake, or sync turned off and on doesn't shorten it.
- **No sequence keeps the Mac stuck.** `NeverStuckWalkTests` walks 2,000 random sequences of 30 events. After each one, once every server's wait is over, the Mac reads and sends again within ten minutes, and it never asks before a wait is over. In half of them providers and iCloud often take up to 15 seconds to answer. The walk runs every job itself, in an order drawn from the seed, so a seed always gives the same run. Before these changes, 1,180 of them ended with no provider read and 1,225 with nothing sent.
- **Signing in to iCloud sends at once.** The account notice shares the readings the Mac already has.
- **A Retry-After survives a relaunch for Codex and Grok Build.** `ProviderWaits` keeps it with the time it was recorded and a digest of the login file's facts (device, inode, size and times, never its contents). Another login, a wait recorded in the future or one longer than six hours is ignored, so a clock set back can't stretch a short wait. The other providers' logins can't be told apart without another Keychain read, so their waits hold only while Tokenroom runs. Plain spacing isn't kept. When Tokenroom's own renewal rewrote the file during the call, the wait stays with the renewed login. Which file states its renewals led to is kept in memory only.

## Resting

- **No looking for an iPhone while iCloud can't be read** (sync off, signed out, paused). The loop starts again within 5 seconds of iCloud becoming readable.
- **Codex sessions are read from where the last reading stopped** (`CodexSessionCache`). The last 64 bytes are compared first, so a file rewritten in place is read again from the start. A reading on an unfinished last line is forgotten if that line is cut, and a read that failed is tried again.
- **A local reading that only got newer** updates memory and the next send. It writes no file and doesn't show as a refresh. A changed value, a due alert or a new history hour still takes the full round. So does a provider that recovers, or an old reading that is confirmed, with the same numbers. A reading that was partly old and stays so is quiet too, and an alert counts as due only when it can go out now. Sleep, quitting and five minutes in memory save the rest.
- **A cancelled wait is really gone** (`TimeLimit`). A cancelled `Task.sleep`, `asyncAfter` or `DispatchWorkItem` still wakes the app when it would have fired. Only a cancelled dispatch timer goes away. Deadlines, the presentation clock and the deferred send use one, on the main queue, where it fires even while every dispatch worker is blocked. A dispatch timer doesn't count time asleep, so `QuotaStore.didWake` sets the last two again.
- **A closed popover leaves its window** (`RestingPopover`). A SwiftUI view in a hidden window still redraws on every reading. Reopened while it closes, it keeps its window and its outside-click monitor.

## For the popover

`QuotaStore.checkingProviders` lists the providers still being asked, in the popover's order, and `checkingSince` says since when. Local readings and providers that are resting don't appear.

## Names in "what used it"

A name is shown only when `PublicUsageName` knows it is public. Any other is "Other". A model it doesn't know is looked up in the OpenRouter list in the app's own `news.json`, at most once an hour. Widgets and the Watch don't have that lookup, so there such a name is "Other".

## A simulated day

Wakeups in 24 hours, with those of cancelled timers. iCloud reads and writes and the reply to the iPhone are identical in all eight. So are provider requests and every reading age with 4 providers. With 19, they stay within one request and about a second.

| Scenario | Before | After | Change |
| --- | ---: | ---: | ---: |
| idle-4 | 13,390 | 9,073 | -32% |
| active-4 | 21,329 | 13,122 | -38% |
| idle-19 | 16,689 | 10,360 | -38% |
| active-19 | 24,648 | 14,431 | -41% |
| popover-4 | 13,644 | 9,212 | -32% |
| news-4 | 15,350 | 11,027 | -28% |
| phone-4 | 20,333 | 13,679 | -33% |
| phone-active-4 | 28,284 | 17,726 | -37% |

The iPhone shares the deadline and wakes 32% to 38% less, also with identical ages.

## Tried and left out

Keeping the presentation clock's earlier timer when the readings change cancelled up to 99% fewer timers but fired out of step with the checks. Setting it once per batch changed nothing. A timer that really cancels keeps every tick where it was.

## What only a signed Mac can confirm

The network notice after a real wake or VPN change, the iCloud account notice, iCloud's own errors, and the energy used.
