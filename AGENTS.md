# Tokenroom

AI usage for 19 providers: a macOS menu-bar app that reads each tool's login, plus an iPhone app with widgets and a Live Activity, and an Apple Watch app with complications, fed through the user's private iCloud. Formerly Headroom (renamed in 2.0; `LegacyMigration` imports Headroom 1.x settings).

Project skills live in `.agents/skills/` (discovered automatically by Codex and Grok Build, symlinked in `.claude/skills/` for Claude Code, and opened directly by path in Antigravity or any other harness). Each `SKILL.md` is a slim index linking to topic-focused files under `references/` — read the relevant entrypoint and only the references your change touches:

- `.agents/skills/tokenroom-macos/SKILL.md`: read before changing the Mac app's UI, design tokens, `MenuBarExtra` behavior, popover meters, Keychain or CLI credential reads, or provider adapters.
- `.agents/skills/tokenroom-apple/SKILL.md`: read before changing the iPhone app, widgets, Live Activity, Apple Watch app and complications, alerts, the News tab, or the iCloud relay.

Do not put personal names, emails, user IDs, or tokens in source, fixtures, logs, screenshots, the snapshot cache (`snapshots.json`), or pull request text.

## Build

Xcode 27 is preferred. `scripts/build.sh` falls back to `swiftc` when Xcode is not installed.

Use `TOKENROOM_SKIP_INSTALL=1` to verify a build without replacing the installed `Tokenroom.app` in `~/Applications` or `/Applications`. Omit `TOKENROOM_SKIP_INSTALL=1` only when the maintainer asks for an install.

```bash
TOKENROOM_SKIP_INSTALL=1 ./scripts/build.sh
```

DerivedData must stay local (`~/Library/Developer/Xcode/DerivedData/Tokenroom` in the primary checkout, or `~/Library/Developer/Xcode/DerivedData/Tokenroom-wt-<hash>` in linked worktrees). Do not let Xcode put build products in the source tree.

Build settings live in `Config/*.xcconfig`, not in `project.pbxproj`. Do not add `DEVELOPMENT_TEAM` or `CODE_SIGN_*` to the project file: they override `Config/Local.xcconfig` (git-ignored; team ID and `TOKENROOM_MAC_SIGNING`). `TOKENROOM_SKIP_INSTALL=1 TOKENROOM_FORCE_SWIFTC=1 ./scripts/build.sh` checks the Command Line Tools fallback; omitting `TOKENROOM_SKIP_INSTALL=1` replaces the installed `Tokenroom.app` with an ad-hoc build that cannot use iCloud.

On the Mac, Tokenroom renews Claude, Grok Build, and Codex access tokens in each tool's own login and writes the new tokens back. It does not keep a separate copy, and it does not refresh any other provider there. On the iPhone, a plan signed in there (Codex, Grok Build, Cursor, Grok Bot) is Tokenroom's own session in the iPhone app's Keychain group, renewed by `PhoneSessionRefresher`; it is never a copy of a Mac login. The iPhone does not sign in to Claude because Anthropic's terms bar other apps from offering a Claude.ai login; any Claude session an earlier version kept is deleted on launch.

## Test

```bash
./scripts/test.sh
./scripts/test.sh --changed
./scripts/typecheck-shared.sh
xcodebuild test -project Tokenroom.xcodeproj -scheme Tokenroom -destination 'platform=macOS'
xcodebuild build -project Tokenroom.xcodeproj -scheme TokenroomMobile -destination 'generic/platform=iOS Simulator'
xcodebuild test -project Tokenroom.xcodeproj -scheme TokenroomMobile -destination 'platform=iOS Simulator,name=<iPhone>'
```

`./scripts/test.sh` runs parallel Mac tests (`TokenroomTests` with the temporary `TOKENROOM_ENOSPC_VOLUME` disk image) and single-arch Mobile `build-for-testing` overlapped with a leased pool simulator boot + `test-without-building` (unsigned by default for fresh clones and worktrees; pass `--signed` for signed iCloud/App Group/Keychain verification, or use the direct `xcodebuild` commands above). `--changed` runs only affected lanes across committed, staged, unstaged, and untracked files.

Replace `<iPhone>` with an iPhone that `xcrun simctl list devices available` shows on this Mac; installed simulators differ between machines, and CI picks the newest one.

Shared logic (relay, alerts, ranking, parsers, forecasts) is tested on the Mac in `TokenroomTests`; `TokenroomMobileTests` covers what only the iPhone app does. The iPhone build also builds the widgets, the Watch app, and its complications. A debug Mac build renders its UI from sample data with `-TokenroomSnapshots <folder>`.

CI (`.github/workflows/ci.yml`) runs the static checks in `scripts/ci-preflight.py`, the `Shared` typecheck, both test targets (the iPhone tests on an unsigned simulator) and the Command Line Tools build. A diff that touches only `README.md`, `CHANGELOG.md` or Markdown under `docs/` skips the Apple job. CI has no signed host, so anything that needs live iCloud, the App Group or Keychain entitlements still needs a local run.

## Code Review Rules

Every reviewer follows these rules: Codex, Claude Code, Grok Build, Antigravity, the advisory CI review (`.github/workflows/claude-review.yml`), and fresh-context review sessions. A review reports evidence; it does not grant merge authority.

This is a solo-maintainer repository: changes go through pull requests, and no second-person approval is required. The maintainer merges. An agent merges only when the maintainer asks for that work, and then only after the `Build and test` job is green on the final head and the review the change's risk calls for found nothing blocking on that head. GitHub does not require `Build and test`, so the merge button works while it is red: check it yourself. AI review stays advisory. Keep the `main` protections against deletion and force-push. Do not request a second contributor or an administrative bypass just to approve the maintainer's own pull request.

### Important (P0/P1)

- The menu bar extra or its popover breaks: the extra overflows, disappears, or stops updating, or the popover fails to open, clips, or loses its meters.
- One provider blanks the others: a missing, expired, or failing session or adapter for one provider empties, hides, or stalls the rest.
- The iCloud relay breaks: the iPhone, widgets, Live Activity, or Watch stop receiving readings, show stale readings as current, or read or write anything outside the user's private iCloud database.
- Keychain or data isolation breaks: a renewed Claude, Grok Build, or Codex token written to the wrong login or corrupting that tool's own login, a separate copy of a Mac login, or an iPhone session that leaves the iPhone app's Keychain group or comes from a Mac login.
- Personal names, emails, user IDs, or tokens in source, fixtures, logs, screenshots, the snapshot cache (`snapshots.json`), or pull request text.
- `DEVELOPMENT_TEAM` or `CODE_SIGN_*` in `Tokenroom.xcodeproj/project.pbxproj`, or build products in the source tree. Build settings belong in `Config/*.xcconfig`.
- Any change that relaxes a gate: `.github/workflows/ci.yml` (a removed or skipped step, `continue-on-error`, a narrower trigger), or disabled or deleted tests in `TokenroomTests` or `TokenroomMobileTests`.
- Style, naming, and refactoring suggestions are Nit at most.

### Evidence

- Cite `file:line` and a concrete failure scenario for every finding.
- Mark a finding Pre-existing when `git blame` shows the code predates the change. Pre-existing findings never block the change.
- When one bug appears in several places, name the bug class and list every instance once.

### Do not report

- What the `CI` workflow already checks, since its result shows on the pull request: Python script unit tests, static preflight invariants, compile errors in `Shared` for macOS, iOS, and watchOS, `TokenroomTests`, the iPhone app, widgets, Watch app, and Watch widgets build, `TokenroomMobileTests` on an unsigned iOS Simulator, and the Command Line Tools build.
- Formatting, generated assets (`*.xcassets`, `AppIcon.icon`, `docs/images/`), and Xcode's own churn in `project.pbxproj` other than build settings.

### Output

- Start with the finding count. When there is nothing to fix, say "No issues found."
- Order findings Important, then Nit (at most five), then Pre-existing.
- After three rounds on the same change, review only the new commits, do not repeat earlier findings, and say whether the approach should change.

## Enforced rules

These rules fail a check. Every other rule in this file has no check behind it: it depends on the author and the reviewer.

| Rule | Enforced by |
| --- | --- |
| No `DEVELOPMENT_TEAM` or `CODE_SIGN_*` in `project.pbxproj` | `check_pbxproj` |
| No tracked build products or `Config/Local.xcconfig` | `check_tracked_build_products` |
| Plists, entitlements and xcconfigs keep their privacy, CloudKit container and read-only relay values | `check_plists_and_xcconfigs` |
| Private CloudKit database only; `SecItem*` calls only in `Shared/Core/BlockingIO.swift`; no Claude sign-in in `TokenroomMobile/` | `check_static_p0_invariants` |
| No API keys, tokens, private keys, home paths or fixture personal data in tracked files | `check_secrets_and_pii`: known patterns only. It skips images, binaries and the paths in `SECRET_SCAN_EXEMPT_PREFIXES`, and never sees names, logs, screenshots or pull request text |
| `ci.yml` keeps its pull request, `main` and schedule triggers, actions pinned to a commit SHA and the `Build and test` job, with no `continue-on-error: true` | `check_ci_workflow_integrity`: that file and those patterns only; any other workflow change is the reviewer's to judge |
| No new comments in Swift, Python, shell, workflow or xcconfig files. A comment about something outside our control ends with `keep-comment(YYYY-MM-DD, @approver): reason` | `check_no_new_comments`, on the diff against `CHANGE_BASE` (or `origin/main` locally) |
| No failed or unexpectedly skipped test; at least 1,344 Mac tests and 77 iPhone tests run | `scripts/ci-test-summary.py` in the `apple` job |
| A `v*` release tag points at a commit whose `Config/Version.xcconfig` declares that `TOKENROOM_MAC_VERSION`; `scripts/release.sh` refuses an uncommitted version bump | `scripts/check-release-tag.py` in `.github/workflows/release-tag.yml` on tag push |

The `check_*` functions live in `scripts/ci-preflight.py`, which the `preflight` job runs. Run it locally with `python3 -B scripts/ci-preflight.py`.
