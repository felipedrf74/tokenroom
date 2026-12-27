---
name: tokenroom-macos
description: "Use when editing Tokenroom/ or Shared/ for the macOS menu-bar app: design tokens, MenuBarExtra, popover styles, credentials, 19 providers, and Mac News."
---

# Tokenroom macOS

Community menu-bar extra. Glance first. Apple-native, not a web page. Bundle ID `app.tokenroom.mac`.

Read only the `references/` file(s) for the subsystem you are changing. For iPhone, widgets, Live Activity, Watch, alerts, and the shared iCloud relay, see [`tokenroom-apple`](../tokenroom-apple/SKILL.md).

## Non-Negotiable Rules

- **Privacy & PII**: Never put personal names, emails, user IDs, tokens, or local home paths in source, fixtures, logs, screenshots, `snapshots.json`, or PR text. Cache percentages, reset times, window/plan names, and amounts only.
- **Independent meters**: Parallel provider refresh (`ProviderClient.fetch()`); one missing, expired, or failing provider must never blank, hide, or stall the others.
- **Credentials & Keychain safety**:
  - Renew access tokens in place (~3 min before expiry) ONLY for Claude (written back via `/usr/bin/security`, never `SecItem*`), Grok Build (`~/.grok/auth.json`, issuer `auth.x.ai`), and Codex (`~/.codex/auth.json`). Never keep a separate copy. Every other login is read-only.
  - All file, SQLite, and `/usr/bin/security` reads run via `BlockingIO` (never main thread or cooperative pool) and serialize automated Keychain work through `KeychainGate`.
  - Direct `SecItem*` calls belong only in `Shared/Core/BlockingIO.swift` (CI preflight enforced).
  - Never trigger login Keychain password prompts during background refresh; check ACL/partition before calling `/usr/bin/security`.
- **Colour is data**: Only a reading carries usage colour (`TokenroomTokens.usageColor`: `#6EC4F5` healthy -> `#F2C416` watch ~50% -> `#E87A10` tight >=75% -> `#D62D26` critical >=90%). Tabs, links, switches, titles, and icons never use usage colours. Popover percentages stay `Color.primary` until critical (`TokenroomTokens.ink(remaining:isStale:)`). Do not duplicate thresholds.
- **No silent install**: Verify builds with `TOKENROOM_SKIP_INSTALL=1 ./scripts/build.sh` unless the maintainer asks to install. Never add `DEVELOPMENT_TEAM` or `CODE_SIGN_*` to `project.pbxproj`.
- **No new comments**: `scripts/ci-preflight.py` rejects new comments in Swift, Python, shell, workflow, and xcconfig diffs unless tagged `keep-comment(YYYY-MM-DD, @approver): reason`.
- **Copy**: No apologies. Errors start with `"Couldn't…"`. Sign-in prompts name the real command (`grok login`, `claude login`, `codex login`, `"Sign in to Grok Bot"`, `"Sign in to Cursor"`).
- **Test host isolation**: Under XCTest (`LaunchEnvironment.isUnitTestHost`), build an inert empty store — no status item, no network checks, no Keychain, no iCloud.

## Architecture Map

| Area | Primary files / types |
| --- | --- |
| Menu bar & popover shell | `Tokenroom/App/` (`AppDelegate`, `NSStatusItem`, `BatchedObservation`, `RestingPopover`), `Tokenroom/Domain/` (`PopoverGroups`, `PopoverOrder`), `Tokenroom/Views/` (`MenuBarLabel`, `PopoverProviderView`) |
| Tokens & shared UI | `Shared/UI/` (`TokenroomTokens`, `MeterTrack`, `Sparkline`, `HeadlineValue`, `ProviderMark`, `TokenroomImage`, `ProviderIcons.xcassets`) |
| Providers & credentials | `Tokenroom/Providers/` (`ProviderClient`, `CredentialReaders`, `LoginSession`, `GrokBotCredentials`, `ClaudeClient`, `GrokClient`, `TokenroomHTTP`), `Shared/Core/BlockingIO.swift` |
| Store, sync & recovery | `QuotaStore`, `RelayPublisher`, `RelayZoneArchive`, `NetworkWatcher`, `TimeLimit`, `UsageActivityWatcher`, `SyncProbe` |
| Settings & News window | `AppDelegate.openSettings` (`NavigationSplitView`, `SettingsSearch`, `APIKeyStore`), `NewsWindowView`, `MacNewsReaderContent`, `NewsDesktopContent`, `SkillsStore` |

## Reference Index (Load on Demand)

| When changing… | Read |
| --- | --- |
| Design tokens, colour-is-data rules, `NSStatusItem`, Percents/Meters layout (`MeterLayout`, 9x18 pt bars, pixel rounding, `BatchedObservation`, `RestingPopover`) | [references/design-and-menubar.md](references/design-and-menubar.md) |
| Any of the 19 providers, shared X Subscription, `ProviderClient`, Claude Keychain & status-line bridge, Grok Bot decrypt/ACL, Cursor/Copilot/Antigravity/Devin/org billing auth & parsing | [references/providers.md](references/providers.md) |
| Timeouts, spacing, `Retry-After`, offline retries, `BlockingIO`, `KeychainGate`, Settings persistence, `APIKeyStore` migration, Sign In, refresh/iCloud/News loops, time zones, icons, Settings v2 | [references/refresh-and-settings.md](references/refresh-and-settings.md) |
| Direct CloudKit reads (`SyncProbe`), alert pruning upkeep (`RelayZoneArchive`), wake/offline/deferred iCloud recovery (`NetworkWatcher`, `TimeLimit.pause`) | [references/sync-and-recovery.md](references/sync-and-recovery.md) |
| Popover styles (Orbit, Instrument, Strata, Aurora, Classic), `PopoverGroups`/`UsageOrder`, detail route, `UsageBreakdown`, `OrgSpend`, shortcuts (`⌘1–⌘9`, `⌘W`, `⌘[`), News window, Settings `NavigationSplitView` | [references/popover-and-settings-ui.md](references/popover-and-settings-ui.md) |
| Mac News Editorial Briefing layout, window sizing (1160x800 default / 820x560 min), freshness counts, excerpt cleaning, `-TokenroomNewsPreview` | [references/mac-news-editorial.md](references/mac-news-editorial.md) |
| Test host contract, copy rules, key validation, presentation clock, elapsed-reset behavior, QA3–QA6 & Skills deadline/fencing contracts | [references/testing-and-verify.md](references/testing-and-verify.md) |
| Historical Mac & Mobile delivery receipts (11 Oct – 29 Nov 2026) and current release status (`v2.6.6` / `1.3.9(1)`) | [references/delivery-history.md](references/delivery-history.md) |

## Quick Commands

- **Preflight**: `python3 -B scripts/ci-preflight.py`
- **Build (no install)**: `TOKENROOM_SKIP_INSTALL=1 ./scripts/build.sh`
- **CLI fallback build**: `TOKENROOM_SKIP_INSTALL=1 TOKENROOM_FORCE_SWIFTC=1 ./scripts/build.sh`
- **Shared typecheck**: `./scripts/typecheck-shared.sh`
- **Tests**: `./scripts/test.sh` (or `./scripts/test.sh --changed`)
- **Debug UI snapshots**: `Tokenroom.app/Contents/MacOS/Tokenroom -TokenroomSnapshots <folder>` (add `-TokenroomPopoverPreview YES` for interactive sample `NSPopover`)
- **iCloud read probe (signed)**: `Tokenroom.app/Contents/MacOS/Tokenroom -TokenroomSyncProbe YES`
- **Micro-benchmarks**: `./scripts/bench-menu-bar.sh`, `./scripts/bench-mac-icons.sh`
