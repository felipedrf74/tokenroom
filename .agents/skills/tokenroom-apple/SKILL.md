---
name: tokenroom-apple
description: "Use when editing TokenroomMobile, TokenroomWidgets, TokenroomWatch, TokenroomWatchWidgets, Shared/Relay, or Shared/Widgets: iCloud relay, Live Activity, alerts, and News."
---

# Tokenroom for iPhone and Apple Watch

The Mac collects; everything else reads. Macs relay readings through the user's private CloudKit database. The iPhone adds providers it reads with its own API keys and plans it signs in to itself (Codex, Grok Build, Cursor, Grok Bot). Claude comes only from a Mac: Anthropic's terms bar other apps from offering a Claude.ai login or keeping its tokens. The Watch reads iCloud directly. There is no Tokenroom server.

Read only the `references/` file(s) for the subsystem you are changing. Mac rules (providers, tokens, the menu bar) are in [`tokenroom-macos`](../tokenroom-macos/SKILL.md).

## Non-Negotiable Rules

- **Private CloudKit only**: Container `iCloud.app.tokenroom`, zone `Tokenroom`, private database only. Never reference `publicCloudDatabase` or `sharedCloudDatabase` (CI preflight enforced). Relay records hold usage numbers, provider/plan names, and reset times only — never tokens, keys, emails, names, account/org IDs, or paths (`testNoKeyMaterialReachesAnyRecord`).
- **No Claude sign-in on iPhone**: `PhoneConnect.productionAllowlist` is `[.openai, .grok, .cursor, .grokBot]` (CI preflight forbids `.claude` and any `claude.ai/oauth|login` URLs in `TokenroomMobile/`). `RetiredSessionPurge` deletes any legacy Claude Keychain session on launch.
- **Target boundaries**:
  - `TokenroomWatch` and `TokenroomWatchWidgets` never compile `Shared/APIKeys` (no keys on Watch).
  - Widgets and both Watch targets build with `TOKENROOM_RELAY_READONLY` (CloudRelay write methods compiled out).
  - Never add `DEVELOPMENT_TEAM` or `CODE_SIGN_*` to `project.pbxproj`; settings live in `Config/*.xcconfig`.
  - Never swallow `WCSession.updateApplicationContext` errors with `try?`/`try!` (CI preflight enforced).
- **Physical device safety**: A development-signed build installed over an App Store build silently switches that phone to CloudKit's Development environment (seeing no Production Mac). Never install or run dev/hosted builds on a physical iPhone or Watch with the App Store build unless asked.
- **App Group & cache integrity**: Write the iPhone App Group cache only through `PhoneCacheAccess.commit` (non-blocking `flock`, `accountGeneration` check, reread + `mergingUpdate`). Never stamp `cloudReadAt` from presentation saves or partial reads.
- **Widget image & budget caps**: `ProviderMark.fitted` caps icons to 64 pt @3x so WidgetKit archiving never fails (`testEveryProviderIconIsSmallEnoughForAWidget`). Background widget reloads stay bounded via `WidgetReloadSchedule` / `WidgetReloadLog`.
- **Freshness honesty**: Elapsed windows show `"Reset · awaiting reading"` with an empty track — never synthesize a live zero, forecast, or alert. Stale readings never raise threshold/reset/balance alerts or advance `lastSeen`.

## Targets Map

| Target | Bundle ID | Compiles |
| --- | --- | --- |
| `TokenroomMobile` (iOS 26) | `app.tokenroom.ios` | `TokenroomMobile/`, Shared Core, Relay, UI, APIKeys, Widgets |
| `TokenroomWidgets` | `…ios.widgets` | `TokenroomWidgets/`, Shared Core, Relay, UI, APIKeys, Widgets |
| `TokenroomWatch` (watchOS 26) | `…ios.watchkitapp` | `TokenroomWatch/`, Shared Core, Relay, UI |
| `TokenroomWatchWidgets` | `…ios.watchkitapp.widgets` | `TokenroomWatchWidgets/`, Shared Core, Relay, UI |
| `TokenroomMobileTests` | `…ios.tests` | `TokenroomMobileTests/`, hosted in the app |

## Reference Index (Load on Demand)

| When changing… | Read |
| --- | --- |
| Xcode targets, synchronized folders, `Config/*.xcconfig`, CloudKit Development vs Production environments, record schema (`Source`, `History`, `Event`, `Prefs`), subscriptions | [references/targets-and-icloud.md](references/targets-and-icloud.md) |
| Freshness tiers (`ReadingFreshness`, `PresentationSchedule`), Live on demand (`LiveDemand`, `LiveResponder`, `watchLive`), Mac FSEvents activity collection, resting poll cadence (`liveDemandAsked`), Direct read (`CloudRelay.contents`), paginated ingestion & recovery | [references/freshness-and-live.md](references/freshness-and-live.md) |
| CloudKit relay writes/conflicts (`AlertPreferencesSync`, `PublicUsageName`, `RelayZoneDeletion`), `RelayMerge` ranking, iPhone-as-collector lifecycle, `KeyFetchGate`, silent pushes | [references/relay-and-merging.md](references/relay-and-merging.md) |
| App Group `ReadingCache`, WatchConnectivity handoff (`TRZ1`, `WatchHandoffAcceptance`, `WatchCacheAccess`), widget/complication refresh & timeline budgets (`WidgetSchedule`, `WidgetReloadLog`), `UsageHistory` pending queue & recovery | [references/cache-watch-and-history.md](references/cache-watch-and-history.md) |
| iPhone widget arrangement & styles (`WidgetArrangement`, List/Tiles/Recommended, `ResetCountdown`, `ProviderMark.fitted`) and Live Activity (`SessionActivityAttributes`, `SessionActivityState`, `LiveActivityFreshness`) | [references/widgets-and-live-activity.md](references/widgets-and-live-activity.md) |
| Cross-device alert rules, deterministic `Event` IDs, `claimAlert`, quiet hours, time zone following, run-out/balance/session alerts, `AlertDeliveryCoordinator` | [references/alerts.md](references/alerts.md) |
| iPhone plan sign-in without a Mac (`PhoneConnect`, `PhoneSignIn`, `PhoneSessionStore`/`Refresher`, `RetiredSessionPurge`, `MacCoveragePause`, `connectOnIPhone`) | [references/iphone-sign-in.md](references/iphone-sign-in.md) |
| News cadence (`NewsCadence`), background/active refresh loops, backoff/offline handling, commit-log & title folding (`FeedParser`, `NewsCache`), `NewsStore` | [references/news-and-skills.md](references/news-and-skills.md) |
| Meters, rings, `PaceTone`, `MeterTrack`, `UsageRing`, `FlatMeter`, `UsageFacts`, shared X panel, dev-cloud notice, and Debug UI launch arguments (`-TokenroomGallery`, `-TokenroomOpen`, `ui-snapshots.sh`) | [references/meters-and-ui-checks.md](references/meters-and-ui-checks.md) |
| Usage tab (`UsageGroups`, `UsageOrder`, `UsageBoard`), `ProviderDetailView`, onboarding, Settings, News tab (`NewsLibrary`, `SkillsStore`, `SkillSelection.curate`, `NewsBriefing` / Today order), provider/app icons, Watch recovery & `SyncHealth` | [references/copy-and-design.md](references/copy-and-design.md) |
| Mac & iPhone News Editorial Briefing layouts, shared parser-boundary excerpt cleaning (`excerptIsPlainText`), `NewsMobileStyle`/`Content`/`Discovery` | [references/news-editorial-briefing.md](references/news-editorial-briefing.md) |
| Reliability update (4 Oct 2026): `CloudRelay` cursor/timeout fencing, `accountGeneration`, Watch pull-refresh, notification durability, QA4–QA6 & release-pass contracts (also applies to Mac) | [references/reliability-and-qa-contracts.md](references/reliability-and-qa-contracts.md) |
| Historical Mobile & Mac delivery receipts (11 Oct – 29 Nov 2026) and App Review status (`1.3.9(1)` / `v2.6.6`) | [references/delivery-history.md](references/delivery-history.md) |

## Quick Commands

- **Shared multi-platform typecheck**: `./scripts/typecheck-shared.sh` (run after any edit under `Shared/`)
- **Preflight**: `python3 -B scripts/ci-preflight.py`
- **All tests / changed lanes**: `./scripts/test.sh` or `./scripts/test.sh --changed`
- **UI snapshots**: `./scripts/ui-snapshots.sh <folder> [mac] [iphone] [watch]`
- **Micro-benchmarks**: `./scripts/bench-usage-board.sh`, `./scripts/bench-news-today.sh`
- **Debug launch flags**: `-sampleMode YES -onboarded YES`, `-TokenroomOpen tokenroom://provider/claude`, `-TokenroomGallery home|lock|list|tiles|compact|few|states`, `-TokenroomUsageScenario recovery|silent-mac|offline|live|old-mac|asleep`
