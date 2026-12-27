# Contributing

Thanks for helping with Tokenroom.

## What to change

Glance first. Keep the extra narrow, Apple-native, and free of identity data.

- Mac UI, tokens, meters, and provider adapters: read `.agents/skills/tokenroom-macos/SKILL.md`.
- iPhone, widgets, Live Activity, Watch, alerts, News, and iCloud relay: read `.agents/skills/tokenroom-apple/SKILL.md`.
- Copy starts with the fact. Errors start with “Couldn't…”.
- Do not put names, emails, user IDs, or tokens in source, fixtures, logs, or `snapshots.json`.

## Build

To verify a build without replacing an installed copy of Tokenroom:

```bash
TOKENROOM_SKIP_INSTALL=1 ./scripts/build.sh
```

Omitting `TOKENROOM_SKIP_INSTALL=1` replaces `~/Applications/Tokenroom.app` (and `/Applications/Tokenroom.app` when writable). Install only when you intend to replace the installed app; agents install only when the maintainer asks.

Xcode 27 is preferred. Command Line Tools are enough for the `swiftc` fallback in `scripts/build.sh`. DerivedData stays at `~/Library/Developer/Xcode/DerivedData/Tokenroom` (or `Tokenroom-wt-<hash>` in linked git worktrees).

There is no Dock icon. After launching an installed copy (`open ~/Applications/Tokenroom.app`), look at the right side of the menu bar.

## Tests

Parser, sign-in, and foundation tests live in `TokenroomTests`. Run them from Xcode, or:

```bash
xcodebuild test -project Tokenroom.xcodeproj -scheme Tokenroom -destination 'platform=macOS'
```

## Sending a change

Do not push to `main`. That branch is protected.

1. Fork the repository.
2. Work on a branch in your fork.
3. Open a pull request against `main`.
4. Wait for the merge. The maintainer merges; an agent merges only when the maintainer asks for that work, after `Build and test` is green on the final head and the review the change's risk calls for found nothing blocking.

A pull request is a request. It is not part of `main` until it is merged under those conditions.

- Keep the change scoped to one problem.
- Include a screenshot of the extra and the popover when UI changes.
- Confirm a missing credential on one provider does not blank the others.
- Do not put names, emails, user IDs, or tokens in the PR.
