# Mac 2.6.6 delivery and mobile 1.3.9 submission — 29 November 2026

**Mac 2.6.6 (1) is public. Mobile 1.3.9 (1) is Waiting for Review**, submitted at 19:59:18 UTC
with automatic release after approval to all users. Approval and public availability of
1.3.9 are pending; submission is not publication. Mobile 1.3.8 was ready for distribution
when 1.3.9 was created.

Both carry live usage on the iPhone (#84) and the message that names a refused key as the
wrong kind of key (#85). What changed is in the changelog's 2.6.6 / 1.3.9 entry.

## Source and verification

| Item | Evidence |
| --- | --- |
| Behaviour changes | #84, merged as `c68253a`; #85, merged as `2c10b14` |
| Release metadata | #86, merged as `431d496e4d8fe14188aae8c9eaf643932dba07d8` |
| Built source | `431d496` for both the Mac and the mobile package, built with Xcode 27.0 (27A266a) on the MacBook Pro |
| Tests | #85: 1,281 Mac tests passed locally, 1 skipped; `TokenroomMobileTests` not run |
| CI | All seven checks passed on #85's head `1586bc5` and on #86's head `0f73df1` |
| Review | #85: one fresh-context review, no blocking finding; its one Nit was fixed in `1586bc5`. #86: one fresh-context review found three release-text claims the code doesn't support (per-reading age on widgets and the Watch, the aging threshold, the reconcile cadence); all fixed in `0f73df1`. The advisory review found no issues on either |
| Preflight | Read-only, on the MacBook Pro before #86: 1.3.8 (1) Ready for Distribution, nothing newer, no submission in flight; notary profile working |

## Public Mac package

[GitHub release v2.6.6](https://github.com/felipedrf74/tokenroom/releases/tag/v2.6.6) was
published at 19:55:58 UTC: not a draft or prerelease, marked latest, tag on `431d496`. Its
assets are `Tokenroom-2.6.6.zip`, `Tokenroom-2.6.6.zip.sha256`, `release-source.json` and
`production-source-inputs.json` (249 source inputs, by the rule that reproduces 2.6.5's file).

- ZIP SHA-256: `498ee26de266958a9b4cf7dc7c442a72bd77de2d0a9d3c3e1f2a3594326d84d2`.
- Executable SHA-256: `3bcab81c76df8a655d7559adc5fe5cacee76a827c4ce4cf379a84aca47782df7`.
- Universal arm64/x86_64, Developer ID, Production iCloud container `iCloud.app.tokenroom`,
  no debug entitlement, embedded provisioning profile.
- Notarization `42976684-deff-490c-8b07-ec3957b25612` accepted; stapled; Gatekeeper says
  "Notarized Developer ID". The public download matched the checksum on both Macs.
- Extract the zip with Finder or `ditto -x -k`, not Info-ZIP `unzip`.

## Installations

| Mac | Previous | Installed | Verification |
| --- | --- | --- | --- |
| MacBook Pro | 2.6.5 (1) | 2.6.6 (1), 19:56:40 UTC | From the public download; executable checksum, strict signature, staple, Gatekeeper and a running process. 2.6.5 kept for rollback |
| Maquinho Pro | 2.6.5 (1) | 2.6.6 (1), 20:00:36 UTC | From the public download; ZIP and executable checksums, strict signature, staple, Gatekeeper and a running process. 2.6.5 kept for rollback |

Both rollback copies are at
`~/Library/Developer/Xcode/Archives/Tokenroom-2.6.6-20261129/rollback/Tokenroom-2.6.5.app` on
their Mac, and pass the strict signature check.

## Signed mobile package and upload

The iPhone app, widgets, Watch app and Watch widgets are all 1.3.9 (1), exported for App Store
Connect on the MacBook Pro. All four passed a strict signature check with Apple Distribution,
carry the Production iCloud environment and the App Group, and have no debug entitlement. The
iPhone app carries the production push environment.

- Local-export IPA SHA-256: `91f221025071618dd813468382f8aac2da75692d0ca5a220b94824274883daf9`.
- One upload through `asc` succeeded; Apple created the upload record at 19:56:26 UTC.
- Apple's processed build: `dd16d199-5487-46ec-8112-b8d60c4792f6`, `VALID`, no non-exempt
  encryption. **Do not upload 1.3.9 (1) again.**
- App Store Connect also lists an empty record for 1.3.9 (1),
  `1d258cfd-64e0-45c8-8176-b190e7d18d97`, created during the local export and still
  `AWAITING_UPLOAD`. Nothing was uploaded to it; 1.3.8 has a stray record like it.

## App Review submission

Done with the App Store Connect API.

- App Store version `ed1f8f41-f0af-4708-ba88-e2f8da0dad95`, 1.3.9, created from 1.3.8's
  metadata. Apple carried 1.3.8's What's New over; it was replaced with the 1.3.9 text from
  `docs/app-store.md` and read back identical before and after submission. Description,
  keywords, URLs and the empty promotional text match 1.3.8; the nine screenshots are unchanged.
- Build 1.3.9 (1) attached; release type automatic after approval; no phased release.
- Review submission `b2657458-103f-467f-bf53-4397778c8f7d`, submitted at 19:59:18 UTC;
  read back as **Waiting for Review**.
- Apple's pre-submission check warned that the keywords repeat words from the name and
  subtitle. The keywords are 1.3.8's, unchanged.

## Not verified

Apple's approval and public availability of 1.3.9. A physical iPhone, Watch and widget, and
live readings between a 2.6.6 Mac and a 1.3.9 iPhone through Production iCloud, were not
exercised with these packages.

## Revert

The Mac: reinstall 2.6.5 from its public release or from the rollback copy on either Mac, and
publish a corrected version; don't overwrite v2.6.6's assets or retag it. Mobile 1.3.9 (1) is
consumed by its upload. Until Apple approves it, the submission can be withdrawn in App Store
Connect (App Review › the submission › Remove). After release, a correction needs a new version.

Local receipts are under `~/Library/Developer/Xcode/Archives/Tokenroom-2.6.6-20261129/` on
the MacBook Pro (`READINESS.md`, the archives, exports, logs, option files, App Store Connect
read-backs and the rollback app).
