## Change

-

Do not push to `main`. The maintainer merges; an agent merges only when the maintainer asks for that work, after `Build and test` is green on the final head and the review the change's risk calls for found nothing blocking.

## Testing

<!-- Which AGENTS.md test commands ran, with their output. CI runs
TokenroomTests and runs TokenroomMobileTests on an unsigned iOS Simulator
(without live iCloud, App Group, or Keychain entitlements), so note any local
signed verification you ran. For UI changes, include a screenshot of the extra
and the popover, or simulator or device evidence. -->

## Risk

<!-- Low, Medium, or High, and which boundaries it touches: the menu bar extra
or popover, provider sessions and token renewal, Keychain groups, the iCloud
relay, entitlements and signing, versioning, personal data. -->

## How to revert

<!-- A revert commit is enough, or what else a rollback needs: a shipped
TestFlight or App Store build, relay records already written in the new
format, migrated settings. -->

## Check

- [ ] No names, emails, user IDs, or tokens in source, fixtures, or screenshots
- [ ] Menu bar extra still fits without overflowing
- [ ] A missing provider session does not blank the others
