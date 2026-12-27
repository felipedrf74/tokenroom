# Tokenroom Apple — Targets, Folders & iCloud Environments

## Targets and folders

| Target | Bundle ID | Compiles |
|---|---|---|
| TokenroomMobile (iOS 26) | `app.tokenroom.ios` | `TokenroomMobile/`, Shared Core, Relay, UI, APIKeys, Widgets |
| TokenroomWidgets | `…ios.widgets` | `TokenroomWidgets/`, Shared Core, Relay, UI, APIKeys, Widgets |
| TokenroomWatch (watchOS 26) | `…ios.watchkitapp` | `TokenroomWatch/`, Shared Core, Relay, UI |
| TokenroomWatchWidgets | `…ios.watchkitapp.widgets` | `TokenroomWatchWidgets/`, Shared Core, Relay, UI |
| TokenroomMobileTests | `…ios.tests` | `TokenroomMobileTests/`, hosted in the app |

Folders are Xcode synchronized groups: a new file in a folder joins every target that uses the folder. `Shared/Widgets` is iPhone-only (app and widgets). The Watch never compiles `Shared/APIKeys`: no keys on the Watch. Widgets and both Watch targets build with `TOKENROOM_RELAY_READONLY`, which leaves `CloudRelay`'s write methods out. The app embeds the widgets (Embed Foundation Extensions) and the Watch app (Embed Watch Content, `$(CONTENTS_FOLDER_PATH)/Watch`). The Watch app embeds its complications.

Settings live in `Config/*.xcconfig` (`Mobile`, `Widgets`, `Watch`, `WatchWidgets`); never add build settings or `DEVELOPMENT_TEAM` to `project.pbxproj`. Info.plist values that must be filled in by the build (`TokenroomCloudContainer`, `TokenroomAppGroup`, `TokenroomKeychainGroup`) are read through `RelayAvailability` and `AppGroup`, which return nil when a build left them empty. A build without a container (no team) runs without iCloud: the iPhone says "This build can't use iCloud" and still reads keys and offers sample data, and the Watch shows sample data. (The plan had such a build show only sample data.)

`./scripts/typecheck-shared.sh` checks Shared for macOS, iOS, and watchOS (`Shared/Widgets` for iOS only). Run it after touching Shared.

## iCloud environments

The container is `iCloud.app.tokenroom` (`TOKENROOM_CK_CONTAINER` in `Config/Base.xcconfig`), zone `Tokenroom`. Builds Xcode installs (development signing) use CloudKit's Development environment; TestFlight, the App Store, and the Developer ID Mac release use Production (`scripts/release.sh` refuses an export without it). Devices see each other only within one environment, so pair them deliberately: an Xcode-built Mac with an iPhone and Watch installed from Xcode, and the notarized Mac with TestFlight or App Store builds.

A development build installed on a phone that has the App Store build replaces it in place: the App Group, the collector ID and the sign-ins stay, the version looks ordinary, and from then on the phone reads and writes the Development database, sees no Production Mac, says "Connected", and doesn't update from the App Store on its own. That happened on the maintainer's iPhone from 15 to 18 November 2026 and was read as a sync bug for four releases (`docs/release-delivery-20261116.md`, "Correction (18 November)"). So: don't install or run a build, or hosted tests, on a physical iPhone or Watch that carries the App Store build unless the maintainer asked for that device; when a task did, say so in its final message and have the App Store build put back. When a device shows no Mac, check the build before the code or the account: `xcrun devicectl device info apps --device <id> --bundle-id app.tokenroom.ios` lists Tokenroom only when it's a developer install, and the App Group preferences can be copied over `devicectl` only from one. A Mac probe that shows no iPhone record written by the version the phone claims to run says the same.

Development builds create record types and fields as they save them. Anything new has to be deployed to Production in CloudKit Console (the container's Schema › Deploy Schema Changes) before a Production build uses it; otherwise its saves fail there. The schema:

| Record type | Records | Fields |
|---|---|---|
| `Source` | one per collector, named by its source ID | `payload` (a `RelayEnvelope`), `kind`, `label`, `checkedAt`, `schema`, `appVersion` |
| `History` | `hist-<source>` | `payload`, `schema` |
| `Event` | one per alert, `evt-…` | `provider`, `level`, `title`, `body`, `resetsAt`, `alertKind`, `alertKey` (queryable: the alert subscription filters on it) |
| `Prefs` | `prefs-alerts` | `payload` |

New data goes inside a `payload` (versioned JSON) rather than into new fields where it can, so it needs no deployment: 2.0.1 added none. The iPhone saves two subscriptions: one on the zone (silent pushes) and one on `Event` creation (visible alerts). It trusts them for a day (`MobileStore.subscriptionsTrusted`) for the same account, iPhone, build and alert keys, and writes them again after that, and once at the next refresh after a record it had read is gone (`SeenRecords`: every source, its own source, the alert choices, or every source created again). A record it has never read is not a deletion, so an iPhone with no Mac or with untouched alert settings writes nothing more.
