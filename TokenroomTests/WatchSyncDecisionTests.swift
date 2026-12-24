import XCTest
@testable import Tokenroom

final class WatchSyncDecisionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "tokenroom.tests.watchsync." + UUID().uuidString
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func provider(_ id: String, checked: Date, used: Double = 40, state: String = "live") -> RelayProvider {
        let window = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: used, resetsAt: now.addingTimeInterval(3 * 86_400), periodSec: 7 * 86_400)
        return RelayProvider(id: id, name: id, shortName: id, monogram: "X", tint: "#000000", state: state, checkedAt: checked,
                             primaryWindowID: window.id, windows: [window])
    }

    private func cache(savedAt: Date, _ providers: [RelayProvider]) -> ReadingCache {
        ReadingCache(savedAt: savedAt, isSample: false, items: providers.map { ReadingCache.Item(provider: $0, source: "Mac") })
    }

    func testAColdWatchHoldsAHandoverUntilItKnowsItsAccount() {
        let handover = cache(savedAt: now, [provider("claude", checked: now)])
        XCTAssertEqual(WatchHandoffAcceptance.decide(handover, validated: false, account: .unknown, signedOutAt: nil), .hold,
                       "A cold background launch hasn't read iCloud or asked for the account")
        XCTAssertEqual(WatchHandoffAcceptance.decide(handover, validated: false, account: .available, signedOutAt: nil), .apply,
                       "accountStatus() said available")
        XCTAssertEqual(WatchHandoffAcceptance.decide(handover, validated: true, account: .unknown, signedOutAt: nil), .apply)
    }

    func testTheFirstNoAccountKeepsTheIPhonesHeldHandover() {
        let held = cache(savedAt: now.addingTimeInterval(-60), [provider("claude", checked: now)])
        let first = WatchHandoffAcceptance.signOutCutoff(now: now, recordedCutoff: nil, held: held)
        XCTAssertLessThan(first, held.savedAt)
        XCTAssertEqual(WatchHandoffAcceptance.decide(held, validated: false, account: .noAccount, signedOutAt: first), .apply)
        let earlier = now.addingTimeInterval(-3600)
        XCTAssertEqual(WatchHandoffAcceptance.signOutCutoff(now: now, recordedCutoff: earlier, held: held), now,
                       "A Watch that recorded a sign-out before closes at once")
        XCTAssertEqual(WatchHandoffAcceptance.decide(held, validated: false, account: .noAccount,
                                                     signedOutAt: WatchHandoffAcceptance.signOutCutoff(now: now, recordedCutoff: earlier, held: held)), .drop)
        XCTAssertEqual(WatchHandoffAcceptance.signOutCutoff(now: now, recordedCutoff: nil, held: nil), now, "Nothing held: closes now")
        var sample = held
        sample.isSample = true
        XCTAssertEqual(WatchHandoffAcceptance.signOutCutoff(now: now, recordedCutoff: nil, held: sample), now, "Sample readings never move it")
    }

    func testWatchComplicationBaselineCatchesUpAfterBackgroundDeferralAndRenewsLiveChecks() {
        let defaults = makeDefaults()
        let initial = cache(savedAt: now, [provider("claude", checked: now, used: 40)])
        WatchComplicationReloadSchedule.record(initial, cutoff: nil, at: now, in: defaults)

        let deferredAt = now.addingTimeInterval(5 * 60)
        let deferred = cache(savedAt: deferredAt, [provider("claude", checked: deferredAt, used: 65)])
        XCTAssertFalse(
            WatchComplicationReloadSchedule.needsReload(
                deferred,
                cutoff: nil,
                since: WatchComplicationReloadSchedule.load(from: defaults),
                at: deferredAt,
                background: true,
                reloads: 0
            ),
            "Background non-threshold change inside changeSpacing is deferred"
        )

        XCTAssertTrue(
            WatchComplicationReloadSchedule.needsReload(
                deferred,
                cutoff: nil,
                since: WatchComplicationReloadSchedule.load(from: defaults),
                at: deferredAt,
                background: true,
                reloadWhenShown: true,
                reloads: WidgetSchedule.busyAllowance
            ),
            "An unlocked pending handover reloads complications when shown numbers changed"
        )

        let openedAt = now.addingTimeInterval(10 * 60)
        var recovered = 0
        if WatchComplicationReloadSchedule.needsReload(
            deferred,
            cutoff: nil,
            since: WatchComplicationReloadSchedule.load(from: defaults),
            at: openedAt,
            background: false,
            reloads: 0
        ) {
            recovered += 1
            WatchComplicationReloadSchedule.record(deferred, cutoff: nil, at: openedAt, in: defaults)
        }
        XCTAssertEqual(recovered, 1, "Opening the Watch app must reload complications for a deferred background save")

        XCTAssertFalse(
            WatchComplicationReloadSchedule.needsReload(
                deferred,
                cutoff: nil,
                since: WatchComplicationReloadSchedule.load(from: defaults),
                at: openedAt.addingTimeInterval(60),
                background: false,
                reloads: 0
            ),
            "Re-opening with no new data does not waste a complication reload"
        )

        let renewedAt = openedAt.addingTimeInterval(WidgetReloadSchedule.checkStep)
        let renewed = cache(savedAt: renewedAt, [provider("claude", checked: renewedAt, used: 65)])
        var renewals = 0
        if WatchComplicationReloadSchedule.needsReload(
            renewed,
            cutoff: nil,
            since: WatchComplicationReloadSchedule.load(from: defaults),
            at: renewedAt,
            background: true,
            reloads: 0
        ) {
            renewals += 1
            WatchComplicationReloadSchedule.record(renewed, cutoff: nil, at: renewedAt, in: defaults)
        }
        XCTAssertEqual(renewals, 1, "Re-confirmed live checks renew complications at 45 minutes")

        var fromPhone = renewed
        fromPhone.accountGeneration = "iphone-gen-1"
        XCTAssertFalse(
            WatchComplicationReloadSchedule.needsReload(
                fromPhone,
                cutoff: nil,
                since: WatchComplicationReloadSchedule.load(from: defaults),
                at: renewedAt.addingTimeInterval(60),
                background: true,
                reloads: 0
            ),
            "Alternating Watch iCloud reads and iPhone handoffs must not mismatch account scope"
        )

        let signedOutAt = renewedAt.addingTimeInterval(120)
        XCTAssertTrue(
            WatchComplicationReloadSchedule.needsReload(
                fromPhone,
                cutoff: signedOutAt,
                since: WatchComplicationReloadSchedule.load(from: defaults),
                at: signedOutAt,
                background: true,
                reloads: 0
            ),
            "A Watch account sign-out cutoff invalidates the prior complication baseline"
        )

        WatchComplicationReloadSchedule.clear(in: defaults)
        XCTAssertTrue(
            WatchComplicationReloadSchedule.needsReload(
                fromPhone,
                cutoff: nil,
                since: WatchComplicationReloadSchedule.load(from: defaults),
                at: renewedAt.addingTimeInterval(180),
                background: true,
                reloads: WidgetSchedule.busyAllowance
            ),
            "Clearing the complication baseline forces the next valid reading to reload"
        )
    }

    func testSyncHealthRecordsFromTwoQueuesKeepBoth() {
        let suite = "tokenroom.tests.synchealth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            SyncHealthLog.record(index.isMultiple(of: 2) ? .handoffSend : .cloudRead, .ok, in: defaults, at: now)
        }
        let health = SyncHealth.load(from: defaults)
        XCTAssertNotNil(health.entry(.handoffSend))
        XCTAssertNotNil(health.entry(.cloudRead))
    }

    func testWithoutAnAccountOrAfterAFailedReadOnlyHandoversSinceTheSignOutApply() {
        let cutoff = now
        let before = cache(savedAt: cutoff.addingTimeInterval(-1), [provider("claude", checked: now)])
        let atCutoff = cache(savedAt: cutoff, [provider("claude", checked: now)])
        let after = cache(savedAt: cutoff.addingTimeInterval(1), [provider("claude", checked: now)])
        for account in [WatchAccountKnowledge.noAccount, .readFailed, .available, .unknown] {
            XCTAssertEqual(WatchHandoffAcceptance.decide(before, validated: false, account: account, signedOutAt: cutoff), .drop, "\(account)")
            XCTAssertEqual(WatchHandoffAcceptance.decide(atCutoff, validated: true, account: account, signedOutAt: cutoff), .drop, "\(account): never one from before the sign-out")
        }
        XCTAssertEqual(WatchHandoffAcceptance.decide(after, validated: false, account: .noAccount, signedOutAt: cutoff), .apply, "iCloud off: the iPhone's readings since the cutoff")
        XCTAssertEqual(WatchHandoffAcceptance.decide(after, validated: false, account: .readFailed, signedOutAt: cutoff), .apply, "iCloud out of reach")
        var sample = after
        sample.isSample = true
        XCTAssertEqual(WatchHandoffAcceptance.decide(sample, validated: true, account: .available, signedOutAt: nil), .drop)
    }

    func testTheGateKeepsWhatItKnowsAndForgetsItAtASignOut() {
        var gate = WatchAccountGate(signedOutAt: now)
        let fresh = cache(savedAt: now.addingTimeInterval(10), [provider("claude", checked: now)])
        XCTAssertEqual(gate.decision(for: fresh), .hold)
        gate.note(.readFailed)
        XCTAssertTrue(gate.accepts(fresh))
        gate.signOut(at: now.addingTimeInterval(20))
        XCTAssertEqual(gate.account, .unknown, "An account change starts over")
        XCTAssertEqual(gate.decision(for: fresh), .drop)
        gate.confirmAvailable()
        gate.note(.readFailed)
        XCTAssertEqual(gate.account, .available, "A later failed check doesn't undo a read that went through")
        XCTAssertEqual(WatchAccountKnowledge(.available), .available)
        XCTAssertEqual(WatchAccountKnowledge(.noAccount), .noAccount)
        XCTAssertEqual(WatchAccountKnowledge(.failed), .readFailed)
        XCTAssertEqual(WatchAccountKnowledge(.unavailable), .unknown, "No iCloud in this build unlocks nothing")
    }

    func testAHeldHandoverIsSavedAndOutlivesTheProcessButNotASignOut() throws {
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(WatchPendingHandoff.fileName)
        let held = cache(savedAt: now, [provider("claude", checked: now)])
        WatchPendingHandoff.save(held, at: url)
        XCTAssertEqual(WatchPendingHandoff.load(at: url, signedOutAt: now.addingTimeInterval(-60)), held)
        XCTAssertNil(WatchPendingHandoff.load(at: url, signedOutAt: now), "Saved before the sign-out: dropped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "And deleted")
        var sample = held
        sample.isSample = true
        WatchPendingHandoff.save(sample, at: url)
        XCTAssertNil(WatchPendingHandoff.load(at: url, signedOutAt: nil))
    }

    func testComplicationsKeepTheIPhonesReadingsWhileTheWatchStaysSignedOut() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        try cache(savedAt: now, [provider("claude", checked: now)]).save(to: url)
        let signedOut = await RelayReadings.cache(at: url, maxAge: 0, budget: 1, now: now.addingTimeInterval(10), defaults: defaults, readOutcome: { .noAccount })
        XCTAssertEqual(signedOut?.items.isEmpty, true)
        let cutoff = try XCTUnwrap(defaults.object(forKey: WatchCacheAccess.cutoffKey) as? Date)
        XCTAssertTrue(WatchCacheAccess.isStillSignedOut(in: defaults))
        let fromPhone = cache(savedAt: cutoff.addingTimeInterval(30), [provider("codex", checked: cutoff.addingTimeInterval(30))])
        try WatchCacheAccess.saveValidated(fromPhone, at: url, defaults: defaults, cutoff: cutoff)
        let later = await RelayReadings.cache(at: url, maxAge: 0, budget: 1, now: cutoff.addingTimeInterval(60), defaults: defaults, readOutcome: { .noAccount })
        XCTAssertEqual(later?.items.map(\.id), ["codex"])
        XCTAssertEqual(defaults.object(forKey: WatchCacheAccess.cutoffKey) as? Date, cutoff, "The cutoff doesn't move")
        let signedIn = cache(savedAt: cutoff.addingTimeInterval(90), [provider("claude", checked: cutoff.addingTimeInterval(90))])
        _ = await RelayReadings.cache(at: url, maxAge: 0, budget: 1, now: cutoff.addingTimeInterval(90), defaults: defaults, readOutcome: { .readings(signedIn) })
        XCTAssertFalse(WatchCacheAccess.isStillSignedOut(in: defaults))
        let again = await RelayReadings.cache(at: url, maxAge: 0, budget: 1, now: cutoff.addingTimeInterval(120), defaults: defaults, readOutcome: { .noAccount })
        XCTAssertEqual(again?.items.isEmpty, true)
        XCTAssertNil(WatchCacheAccess.load(at: url, defaults: defaults))
        WatchCacheAccess.confirmNoAccount(in: defaults, at: cutoff.addingTimeInterval(150))
        WatchCacheAccess.invalidate(in: defaults, at: cutoff.addingTimeInterval(160))
        XCTAssertFalse(WatchCacheAccess.isStillSignedOut(in: defaults))
    }

    func testAnAccountOnlyTheAccountCheckSawEndsStillSignedOut() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        let t1 = now
        WatchCacheAccess.confirmNoAccount(in: defaults, at: t1)
        XCTAssertTrue(WatchCacheAccess.isStillSignedOut(in: defaults))
        WatchCacheAccess.note(.available, in: defaults)
        let t2 = t1.addingTimeInterval(600)
        let handover = cache(savedAt: t2, [provider("claude", checked: t2)])
        try WatchCacheAccess.saveValidated(handover, at: url, defaults: defaults, cutoff: t1)
        XCTAssertEqual(WatchCacheAccess.load(at: url, defaults: defaults), handover)
        let t3 = t2.addingTimeInterval(20 * 60)
        let shown = await RelayReadings.cache(at: url, maxAge: 15 * 60, budget: 1, now: t3, defaults: defaults, readOutcome: { .noAccount })
        XCTAssertEqual(shown?.items.isEmpty, true, "The handover from while signed in isn't shown")
        XCTAssertEqual(defaults.object(forKey: WatchCacheAccess.cutoffKey) as? Date, t3, "A new cutoff")
        XCTAssertNil(WatchCacheAccess.load(at: url, defaults: defaults))
        WatchCacheAccess.note(.failed, in: defaults)
        WatchCacheAccess.note(.noAccount, in: defaults)
        XCTAssertTrue(WatchCacheAccess.isStillSignedOut(in: defaults))
    }

    @MainActor
    func testTheWatchAppliesICloudBeforeTheIPhonesReplyComes() async {
        let events = LockedBox<[String]>([])
        let cloudApplied = AsyncTestGate()
        await WatchRefreshOrder.run(
            cloud: { "cloud" },
            phone: {
                await cloudApplied.wait()
                events.value.append("phone answered")
                return "phone"
            },
            applyCloud: { (outcome: String) in
                events.value.append("applied \(outcome)")
                cloudApplied.open()
                return true
            },
            applyPhone: { (reply: String) in events.value.append("applied \(reply)") }
        )
        XCTAssertEqual(events.value, ["applied cloud", "phone answered", "applied phone"])
    }

    @MainActor
    func testAnAccountChangeDuringTheReadSkipsTheReplyWithoutWaitingForIt() async {
        let events = LockedBox<[String]>([])
        let started = Date()
        await WatchRefreshOrder.run(
            cloud: { "cloud" },
            phone: { () async -> String in
                do {
                    try await Task.sleep(for: .seconds(5))
                    return "phone"
                } catch {
                    events.value.append("phone cancelled")
                    return "cancelled"
                }
            },
            applyCloud: { (_: String) in false },
            applyPhone: { (_: String) in events.value.append("applied phone") }
        )
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "Not held by the reply")
        XCTAssertFalse(events.value.contains("applied phone"))
    }

    @MainActor
    func testWatchBackgroundRefreshWakesIPhoneOnlyWhenNeededOverSimulatedDay() async {
        func makeMacCache(at date: Date, checkedAt: Date, codexOnPhoneToo: Bool = false) -> ReadingCache {
            let claude = provider("claude", checked: checkedAt, used: 42)
            let codex = provider("openai", checked: checkedAt, used: 35)
            let macSource = RelayMerge.Source(
                id: "src-mac",
                label: "Mac",
                envelope: RelayEnvelope(producer: "mac", appVersion: "2.6.12", checkedAt: checkedAt, providers: [claude, codex]),
                kind: .mac
            )
            var result = ReadingCache(
                savedAt: date,
                isSample: false,
                items: [
                    ReadingCache.Item(provider: claude, source: "Mac", origin: .mac, sourceID: "src-mac"),
                    ReadingCache.Item(provider: codex, source: "Mac", origin: .mac, sourceID: "src-mac"),
                ]
            )
            result.relaySnapshot = .init(checkedAt: date, sources: [.init(macSource)])
            if codexOnPhoneToo {
                let phoneCodex = provider("openai", checked: checkedAt.addingTimeInterval(-60), used: 35)
                let phoneSource = RelayMerge.Source(
                    id: "src-phone",
                    label: "This iPhone",
                    envelope: RelayEnvelope(producer: "iphone", appVersion: "1.4.0", checkedAt: checkedAt.addingTimeInterval(-60), providers: [phoneCodex]),
                    kind: .thisPhone
                )
                result.localSource = .init(phoneSource)
            }
            return result
        }

        let beforeWakeups = LockedBox(0)
        let afterWakeups = LockedBox(0)
        for tick in 0..<96 {
            let tickTime = now.addingTimeInterval(Double(tick) * 15 * 60)
            let checked = tick < 64 ? tickTime.addingTimeInterval(-120) : now.addingTimeInterval(63 * 15 * 60)
            let macOnly = makeMacCache(at: tickTime, checkedAt: checked)
            await WatchRefreshOrder.run(
                cloud: { RelayReadings.Outcome.readings(macOnly) },
                phone: { () async -> ReadingCache? in
                    beforeWakeups.value += 1
                    return nil
                },
                applyCloud: { _ in true },
                applyPhone: { _ in }
            )
            await WatchRefreshOrder.runBackground(
                cloud: { RelayReadings.Outcome.readings(macOnly) },
                phone: { () async -> ReadingCache? in
                    afterWakeups.value += 1
                    return nil
                },
                applyCloud: { _ in true },
                shouldWakePhone: { outcome in WatchBackgroundPhoneWake.shouldWake(after: outcome, cache: macOnly, now: tickTime) },
                applyPhone: { _ in }
            )
        }
        XCTAssertEqual(beforeWakeups.value, 96)
        XCTAssertEqual(afterWakeups.value, 0)

        let sharedLive = makeMacCache(at: now, checkedAt: now.addingTimeInterval(-120), codexOnPhoneToo: true)
        XCTAssertFalse(WatchBackgroundPhoneWake.shouldWake(after: .readings(sharedLive), cache: sharedLive, now: now))

        let sharedMacStale = makeMacCache(at: now, checkedAt: now.addingTimeInterval(-4000), codexOnPhoneToo: true)
        XCTAssertTrue(WatchBackgroundPhoneWake.shouldWake(after: .readings(sharedMacStale), cache: sharedMacStale, now: now))

        var phoneOnlyCache = makeMacCache(at: now, checkedAt: now.addingTimeInterval(-120))
        let openrouter = provider("openrouter", checked: now.addingTimeInterval(-300), used: 20)
        phoneOnlyCache.items.append(ReadingCache.Item(provider: openrouter, source: "iPhone", origin: .otherPhone, sourceID: "src-phone"))
        XCTAssertTrue(WatchBackgroundPhoneWake.shouldWake(after: .readings(phoneOnlyCache), cache: phoneOnlyCache, now: now))

        let liveMac = makeMacCache(at: now, checkedAt: now.addingTimeInterval(-120))
        XCTAssertTrue(WatchBackgroundPhoneWake.shouldWake(after: .failed, cache: liveMac, now: now))
        XCTAssertTrue(WatchBackgroundPhoneWake.shouldWake(after: .partial(liveMac), cache: liveMac, now: now))
        XCTAssertTrue(WatchBackgroundPhoneWake.shouldWake(after: .noAccount, cache: liveMac, now: now))
        XCTAssertFalse(WatchBackgroundPhoneWake.shouldWake(after: .unavailable, cache: SampleData.cache(now: now), now: now))

        let foregroundWakeups = LockedBox(0)
        await WatchRefreshOrder.run(
            cloud: { RelayReadings.Outcome.readings(liveMac) },
            phone: { () async -> ReadingCache? in
                foregroundWakeups.value += 1
                return nil
            },
            applyCloud: { _ in true },
            applyPhone: { _ in }
        )
        XCTAssertEqual(foregroundWakeups.value, 1)

        var gate = WatchRefreshGate()
        XCTAssertTrue(gate.begin(force: true, background: true, now: now))
        XCTAssertFalse(gate.begin(force: true, background: false, now: now.addingTimeInterval(1)))
        let followUp = gate.finishWithMode()
        XCTAssertTrue(followUp.shouldRetry)
        XCTAssertFalse(followUp.background)
    }

    @MainActor
    func testWatchBackgroundRefreshStartsPhoneFallbackWhileCloudHangsWithoutWakingHealthyCloud() async {
        let healthyWakeups = LockedBox(0)
        await WatchRefreshOrder.runBackground(
            cloud: {
                try? await Task.sleep(for: .milliseconds(30))
                return "mac-only"
            },
            phone: {
                healthyWakeups.value += 1
                return "phone"
            },
            applyCloud: { _ in true },
            shouldWakePhone: { _ in false },
            applyPhone: { _ in }
        )
        XCTAssertEqual(healthyWakeups.value, 0, "Healthy iCloud answer must never wake the iPhone")

        let phoneStarted = AsyncTestGate()
        let phoneStartedBeforeCloudFinished = LockedBox(false)
        let phoneCalls = LockedBox(0)
        let applied = LockedBox<[String]>([])
        let started = Date()
        await WatchRefreshOrder.runBackground(
            cloud: {
                let sawPhone = await TimeLimit.run(4.5, otherwise: false) {
                    await phoneStarted.wait()
                    return true
                }
                phoneStartedBeforeCloudFinished.value = sawPhone
                return "cloud-timed-out"
            },
            phone: {
                phoneCalls.value += 1
                phoneStarted.open()
                return "phone-cache"
            },
            applyCloud: { outcome in
                applied.value.append(outcome)
                return true
            },
            shouldWakePhone: { _ in true },
            applyPhone: { reply in
                applied.value.append(reply)
            }
        )
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(WatchRefreshOrder.backgroundPhoneDelay, 3)
        XCTAssertTrue(phoneStartedBeforeCloudFinished.value, "Background refresh must ask the iPhone when iCloud has not answered in ~3s")
        XCTAssertEqual(phoneCalls.value, 1, "Fallback phone request must be reused rather than called twice")
        XCTAssertEqual(applied.value, ["cloud-timed-out", "phone-cache"])
        XCTAssertGreaterThanOrEqual(elapsed, 2.5, "Must wait for iCloud before waking the iPhone")
        XCTAssertLessThan(elapsed, 4.4)

        let lateCloudAppliedPhone = LockedBox(false)
        let latePhoneStarted = AsyncTestGate()
        let lateStarted = Date()
        await WatchRefreshOrder.runBackground(
            cloud: {
                await latePhoneStarted.wait()
                return "late-mac-only"
            },
            phone: {
                latePhoneStarted.open()
                try? await Task.sleep(for: .seconds(5))
                return "phone-late"
            },
            phoneFallbackDelay: 0.03,
            applyCloud: { _ in true },
            shouldWakePhone: { _ in false },
            applyPhone: { _ in lateCloudAppliedPhone.value = true }
        )
        XCTAssertFalse(lateCloudAppliedPhone.value)
        XCTAssertLessThan(Date().timeIntervalSince(lateStarted), 1.5, "Late Mac-only cloud answer must cancel started fallback without blocking")

        let accountChangedAppliedPhone = LockedBox(false)
        let accountPhoneStarted = AsyncTestGate()
        let accountStarted = Date()
        await WatchRefreshOrder.runBackground(
            cloud: {
                await accountPhoneStarted.wait()
                return "cloud-stale-account"
            },
            phone: {
                accountPhoneStarted.open()
                try? await Task.sleep(for: .seconds(5))
                return "phone-stale"
            },
            phoneFallbackDelay: 0.03,
            applyCloud: { _ in false },
            shouldWakePhone: { _ in true },
            applyPhone: { _ in accountChangedAppliedPhone.value = true }
        )
        XCTAssertFalse(accountChangedAppliedPhone.value)
        XCTAssertLessThan(Date().timeIntervalSince(accountStarted), 1.5, "Account change must cancel started fallback without blocking")
    }

    @MainActor
    func testWatchBackgroundRefreshAppliesFinishedPhoneReplyWhenTaskIsCancelledWhileKeepingAccountCheck() async {
        let replied = AsyncTestGate()
        let applied = LockedBox<[String]>([])
        let run = Task { @MainActor in
            await WatchRefreshOrder.runBackground(
                cloud: { () async -> String in
                    try? await Task.sleep(for: .seconds(10))
                    return "cloud-timed-out"
                },
                phone: { () async -> String in
                    replied.open()
                    return "phone-cache"
                },
                phoneFallbackDelay: 0.05,
                applyCloud: { _ in true },
                shouldWakePhone: { _ in true },
                applyPhone: { applied.value.append($0) }
            )
        }
        await replied.wait()
        try? await Task.sleep(for: .milliseconds(150))
        run.cancel()
        await run.value
        XCTAssertEqual(applied.value, ["phone-cache"])

        let accountReplied = AsyncTestGate()
        let accountApplied = LockedBox<[String]>([])
        let accountRun = Task { @MainActor in
            await WatchRefreshOrder.runBackground(
                cloud: { () async -> String in
                    try? await Task.sleep(for: .seconds(10))
                    return "cloud-timed-out"
                },
                phone: { () async -> String in
                    accountReplied.open()
                    return "phone-stale-account"
                },
                phoneFallbackDelay: 0.05,
                applyCloud: { _ in false },
                shouldWakePhone: { _ in true },
                applyPhone: { accountApplied.value.append($0) }
            )
        }
        await accountReplied.wait()
        try? await Task.sleep(for: .milliseconds(150))
        accountRun.cancel()
        await accountRun.value
        XCTAssertTrue(accountApplied.value.isEmpty)

        let inFlightStarted = AsyncTestGate()
        let inFlightApplied = LockedBox<[String]>([])
        let started = Date()
        let inFlightRun = Task { @MainActor in
            await WatchRefreshOrder.runBackground(
                cloud: { () async -> String in
                    try? await Task.sleep(for: .seconds(10))
                    return "cloud-timed-out"
                },
                phone: { () async -> String in
                    inFlightStarted.open()
                    try? await Task.sleep(for: .seconds(5))
                    return "phone-cancelled"
                },
                phoneFallbackDelay: 0.05,
                applyCloud: { _ in true },
                shouldWakePhone: { _ in true },
                applyPhone: { inFlightApplied.value.append($0) }
            )
        }
        await inFlightStarted.wait()
        try? await Task.sleep(for: .milliseconds(50))
        inFlightRun.cancel()
        await inFlightRun.value
        XCTAssertTrue(inFlightApplied.value.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
    }

    func testTheIPhonesReadingsClearCouldntReachICloudButNotSignedOut() {
        XCTAssertNil(WatchProblem.unreachable.afterPhoneData())
        XCTAssertEqual(WatchProblem.noAccount.afterPhoneData(), .noAccount)
    }

    func testAReadingCheckedAgainHalfAnHourLaterIsHandedOverWithTheSameNumbers() {
        let handedOver = WatchHandoffSchedule.checks(in: cache(savedAt: now, [provider("claude", checked: now), provider("codex", checked: now)]))
        let fiveLater = cache(savedAt: now.addingTimeInterval(300), [provider("claude", checked: now.addingTimeInterval(300)), provider("codex", checked: now)])
        let later = cache(savedAt: now.addingTimeInterval(31 * 60), [provider("claude", checked: now.addingTimeInterval(31 * 60)), provider("codex", checked: now)])
        XCTAssertEqual(fiveLater.materialHash(at: fiveLater.savedAt), later.materialHash(at: later.savedAt), "The numbers are the same at each handoff")
        XCTAssertFalse(WatchHandoffSchedule.checksMoved(WatchHandoffSchedule.checks(in: fiveLater), since: handedOver), "+5 minutes: not yet")
        XCTAssertTrue(WatchHandoffSchedule.checksMoved(WatchHandoffSchedule.checks(in: later), since: handedOver), "+31 minutes: handed over")
    }

    func testAStaleProviderDoesntHoldBackTheOthersHandover() {
        let old = now.addingTimeInterval(-3 * 86_400)
        let handedOver = WatchHandoffSchedule.checks(in: cache(savedAt: now, [provider("stale", checked: old, state: "stale"), provider("claude", checked: now)]))
        let later = cache(savedAt: now.addingTimeInterval(40 * 60), [provider("stale", checked: old, state: "stale"), provider("claude", checked: now.addingTimeInterval(40 * 60))])
        XCTAssertTrue(WatchHandoffSchedule.checksMoved(WatchHandoffSchedule.checks(in: later), since: handedOver),
                      "The oldest check overall is pinned by the stale one; Claude's moved")
        let added = cache(savedAt: now.addingTimeInterval(40 * 60), [provider("new", checked: now.addingTimeInterval(40 * 60))])
        XCTAssertFalse(WatchHandoffSchedule.checksMoved(WatchHandoffSchedule.checks(in: added), since: handedOver),
                       "A provider new to the Watch is a change of what's drawn, handed over for that")
    }

    func testWidgetsAndComplicationsReloadFiveMinutesBeforeAReadingGoesStale() {
        let checked = now.addingTimeInterval(-50 * 60)
        let item = ReadingCache.Item(provider: provider("claude", checked: checked), source: "Mac")
        XCTAssertEqual(WidgetSchedule.nextReload(after: now, items: [item]), checked.addingTimeInterval(55 * 60),
                       "Five minutes before the hour, not a second after it")
        let fresh = ReadingCache(savedAt: now.addingTimeInterval(-60), isSample: false, items: [item])
        XCTAssertFalse(fresh.nearsStale(at: now))
        XCTAssertTrue(RelayReadings.isRecent(fresh, maxAge: 15 * 60, now: now, keepsSamples: false))
        let reload = checked.addingTimeInterval(55 * 60)
        XCTAssertTrue(fresh.nearsStale(at: reload))
        XCTAssertFalse(RelayReadings.isRecent(fresh, maxAge: 15 * 60, now: reload, keepsSamples: false),
                       "Saved minutes ago, but its reading is about to fade: read iCloud again")
        XCTAssertFalse(fresh.nearsStale(at: checked.addingTimeInterval(61 * 60)), "Already stale: not read on every reload")
    }

    func testALiveActivityStateSavedByAnEarlierVersionStillDecodes() throws {
        struct Earlier: Codable {
            var used: Double
            var resetsAt: Date
            var isStale: Bool
            var warnedRunsOut: Bool?
            var awaitingReading: Bool?
        }
        let resets = now.addingTimeInterval(3600)
        for encoder in [JSONEncoder(), RelayEnvelope.encoder] {
            let data = try encoder.encode(Earlier(used: 42, resetsAt: resets, isStale: false, warnedRunsOut: true, awaitingReading: nil))
            let decoder = encoder === RelayEnvelope.encoder ? RelayEnvelope.decoder : JSONDecoder()
            let state = try decoder.decode(SessionActivityState.self, from: data)
            XCTAssertEqual(state, SessionActivityState(used: 42, resetsAt: resets, isStale: false, warnedRunsOut: true, awaitingReading: nil, checkedAt: nil))
            XCTAssertEqual(LiveActivityFreshness.staleDate(resetsAt: resets, checkedAt: state.checkedAt), resets, "Stale at its reset, as before")
        }
        let current = SessionActivityState(used: 42, resetsAt: resets, isStale: false, checkedAt: now)
        XCTAssertEqual(try JSONDecoder().decode(SessionActivityState.self, from: JSONEncoder().encode(current)), current)
    }

    func testALiveActivityGoesStaleAnHourAfterItsCheckWhenThatComesBeforeTheReset() {
        let reset = now.addingTimeInterval(4 * 3600)
        XCTAssertEqual(LiveActivityFreshness.staleDate(resetsAt: reset, checkedAt: now), now.addingTimeInterval(3601))
        XCTAssertEqual(LiveActivityFreshness.staleDate(resetsAt: now.addingTimeInterval(1800), checkedAt: now), now.addingTimeInterval(1800))
    }

    func testStaleBeforeTheResetIsShownApartFromResetAwaitingAReading() {
        let reset = now.addingTimeInterval(4 * 3600)
        let state = SessionActivityState(used: 64, resetsAt: reset, isStale: false, checkedAt: now)
        let live = state.shown(isStale: false, now: now.addingTimeInterval(600))
        XCTAssertFalse(live.isStale)
        let aged = state.shown(isStale: true, now: now.addingTimeInterval(3600))
        XCTAssertTrue(aged.isStale)
        XCTAssertNotEqual(aged.awaitingReading, true, "Not reset: the last percentage, faded")
        XCTAssertTrue(aged.isStaleBeforeReset)
        XCTAssertEqual(aged.used, 64)
        let agedUnmarked = state.shown(isStale: false, now: now.addingTimeInterval(3700))
        XCTAssertTrue(agedUnmarked.isStaleBeforeReset, "Over an hour old even before ActivityKit marks it")
        let reset1 = state.shown(isStale: true, now: reset)
        XCTAssertEqual(reset1.awaitingReading, true)
        XCTAssertFalse(reset1.isStaleBeforeReset)
        let earlier = SessionActivityState(used: 64, resetsAt: reset, isStale: false)
        XCTAssertEqual(earlier.shown(isStale: true, now: now).awaitingReading, true,
                       "An earlier activity went stale only at its reset, so stale still means reset there")
    }

    func testALiveActivityIsUpdatedForANewerCheckOnceItHasMovedAFewMinutes() {
        let old = SessionActivityState(used: 50, resetsAt: now.addingTimeInterval(3600), isStale: false, checkedAt: now)
        var same = old
        same.checkedAt = now.addingTimeInterval(60)
        XCTAssertFalse(LiveActivityFreshness.needsUpdate(from: old, to: same))
        same.checkedAt = now.addingTimeInterval(5 * 60)
        XCTAssertTrue(LiveActivityFreshness.needsUpdate(from: old, to: same), "Moves the stale date")
        var moved = old
        moved.used = 51
        XCTAssertTrue(LiveActivityFreshness.needsUpdate(from: old, to: moved))
        var earlier = old
        earlier.checkedAt = nil
        XCTAssertTrue(LiveActivityFreshness.needsUpdate(from: earlier, to: old), "An earlier activity gets its check")
    }

    private func nineteenProviders() -> ReadingCache {
        let hourStart = UsageHistory.hourStart(now)
        let items = Provider.allCases.map { key -> ReadingCache.Item in
            let windows = [
                RelayWindow(id: "session", kind: "session", title: "5-hour", used: 37.5, resetsAt: now.addingTimeInterval(2 * 3600), periodSec: 5 * 3600,
                            startsAt: now.addingTimeInterval(-3 * 3600), pace: RelayPace(runsOutAt: now.addingTimeInterval(4 * 3600))),
                RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 61.25, resetsAt: now.addingTimeInterval(3 * 86_400), periodSec: 7 * 86_400,
                            startsAt: now.addingTimeInterval(-4 * 86_400), amount: QuotaAmount(used: 61.25, limit: 100, remaining: 38.75, unit: "usd")),
                RelayWindow(id: "weekly-model", kind: "weekly", title: "Weekly · model", used: 12, resetsAt: now.addingTimeInterval(3 * 86_400), periodSec: 7 * 86_400),
            ]
            let provider = RelayProvider(id: key.rawValue, name: key.displayName, shortName: key.shortName, monogram: "XY", tint: "#123456", state: "live",
                                         message: nil, checkedAt: now, fetchedAt: now, plan: "Max 20x", primaryWindowID: "weekly", windows: windows)
            var history: [String: UsageHistory] = [:]
            for window in windows {
                var week = UsageHistory(endingAt: now)
                for hour in 0..<UsageHistory.capacity {
                    let date = week.start.addingTimeInterval(Double(hour) * UsageHistory.step)
                    week.record(Double((hour * 7 + window.id.count) % 100), at: date)
                    if key.category == .apiBalance, window.id == "weekly" {
                        week.recordAmount(Double(10_000 - hour * 13) / 100, unit: "usd", at: date)
                    }
                }
                _ = week.recordResetTime(now.addingTimeInterval(-86_400), at: hourStart)
                history[window.id] = week
            }
            return ReadingCache.Item(provider: provider, source: "Mac", history: history, origin: .mac, sourceID: "mac-source")
        }
        let mac = RelayMerge.Source(id: "mac-source", label: "Mac", envelope: RelayEnvelope(producer: "mac", appVersion: "2.6.0", checkedAt: now, providers: items.map(\.provider)), kind: .mac)
        let phone = RelayMerge.Source(id: "phone-source", label: "This iPhone", envelope: RelayEnvelope(producer: "iphone", appVersion: "1.3.0", checkedAt: now, providers: Array(items.prefix(5).map(\.provider))), kind: .thisPhone)
        var cache = ReadingCache(savedAt: now, isSample: false, items: items)
        cache.relaySnapshot = .init(checkedAt: now, sources: [ReadingCache.SourceSnapshot(mac)])
        cache.localSource = ReadingCache.SourceSnapshot(phone)
        return cache
    }

    func testTheWatchPayloadFitsIn48KBWithEveryProviderAndItsMembership() throws {
        let cache = nineteenProviders()
        XCTAssertEqual(cache.items.count, 19)
        let whole = try RelayEnvelope.encoder.encode(cache)
        XCTAssertGreaterThan(whole.count, WatchHandoff.payloadLimit, "The fixture is over the limit with a whole week")
        let encoded = try XCTUnwrap(WatchHandoff.encodedReadings(cache))
        XCTAssertTrue(encoded.data.starts(with: WatchHandoff.compressedMagic), "Watch payload is compressed")
        XCTAssertLessThanOrEqual(encoded.data.count, WatchHandoff.payloadLimit)
        XCTAssertFalse(encoded.isOverLimit)
        XCTAssertNil(encoded.historyHours, "Fits comfortably under 48 KB without dropping pace history")
        let context = WatchHandoff.context(readings: encoded.data, connectAvailable: true)
        let sent = try XCTUnwrap(WatchHandoff.payload(in: context)?.cache, "The Watch reads it")
        XCTAssertEqual(sent.items.map(\.id), cache.items.map(\.id), "Every provider")
        XCTAssertEqual(sent.items.map(\.provider), cache.items.map(\.provider), "Readings as they were")
        XCTAssertEqual(sent.localSource, cache.localSource, "The phone's own membership")
        XCTAssertEqual(sent.relaySnapshot, cache.relaySnapshot, "iCloud's membership")
        let original = try XCTUnwrap(cache.items.first?.history["weekly"])
        let trimmed = try XCTUnwrap(sent.items.first?.history["weekly"])
        XCTAssertEqual(trimmed.used, Array(original.used.suffix(WatchHandoff.paceHistoryHours)), "The latest pace hours")
        XCTAssertEqual(trimmed.end, original.end)
        XCTAssertNil(trimmed.amounts, "Watch does not render balance sparklines")
        let originalWindow = try XCTUnwrap(cache.items.first?.provider.windows.first { $0.id == "weekly" })
        XCTAssertEqual(
            UsageRanking.pace(for: originalWindow, isStale: false, history: trimmed, now: now),
            UsageRanking.pace(for: originalWindow, isStale: false, history: original, now: now),
            "Watch pace matches the full week"
        )
        let tight = try XCTUnwrap(WatchHandoff.encodedReadings(cache, limit: encoded.data.count - 1))
        XCTAssertEqual(tight.historyHours, 0, "Falls back to dropping history when tighter than pace payload")
        let tightSent = try XCTUnwrap(WatchHandoff.decodeReadings(tight.data))
        XCTAssertEqual(tightSent.items.map(\.provider), cache.items.map(\.provider))
        XCTAssertEqual(tightSent.localSource, cache.localSource)
        XCTAssertEqual(tightSent.relaySnapshot, cache.relaySnapshot)
        let small = cache.trimmingHistory(toLast: 0)
        XCTAssertNil(WatchHandoff.encodedReadings(small)?.historyHours)
    }

    func testAShortenedHistoryCanStillBeRecordedInto() {
        var week = UsageHistory(endingAt: now)
        week.record(30, at: now)
        var short = try? XCTUnwrap(week.trimmed(toLast: 48))
        XCTAssertEqual(short?.used.count, 48)
        XCTAssertEqual(short?.end, week.end)
        short?.record(45, at: now.addingTimeInterval(2 * 3600))
        XCTAssertEqual(short?.used.count, UsageHistory.capacity, "Filled out to the week first")
        XCTAssertEqual(short?.points.last?.used, 45)
        XCTAssertEqual(short?.points.first?.used, 30)
        XCTAssertNil(week.trimmed(toLast: 0))
    }

    func testSyncHealthHoldsOnlyDatesAndCodes() throws {
        let defaults = makeDefaults()
        SyncHealthLog.record(.cloudRead, .ok, in: defaults, at: now)
        SyncHealthLog.record(.cloudRead, .timedOut, in: defaults, at: now.addingTimeInterval(60))
        SyncHealthLog.record(.handoffSend, .trimmed, in: defaults, at: now.addingTimeInterval(120))
        SyncHealthLog.record(.handoffReceive, .held, in: defaults, at: now.addingTimeInterval(180))
        let health = SyncHealth.load(from: defaults)
        XCTAssertEqual(health.entry(.cloudRead), SyncHealth.Entry(at: now.addingTimeInterval(60), code: .timedOut, lastOK: now))
        XCTAssertEqual(health.entry(.handoffSend)?.lastOK, now.addingTimeInterval(120), "Sent, trimmed, counts as sent")
        XCTAssertNil(health.entry(.handoffReceive)?.lastOK)
        XCTAssertNil(health.entry(.phoneReply))

        let data = try XCTUnwrap(defaults.data(forKey: SyncHealth.defaultsKey))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["entries"])
        let entries = try XCTUnwrap(object["entries"] as? [String: [String: Any]])
        let channels = Set(SyncHealth.Channel.allCases.map(\.rawValue))
        let codes = Set(SyncHealth.Code.allCases.map(\.rawValue))
        for (channel, entry) in entries {
            XCTAssertTrue(channels.contains(channel), channel)
            XCTAssertTrue(Set(entry.keys).isSubset(of: ["at", "code", "lastOK"]), "\(entry.keys)")
            for (key, value) in entry {
                if key == "code" {
                    XCTAssertTrue(codes.contains(value as? String ?? ""), "An enum code, not free text: \(value)")
                } else {
                    XCTAssertTrue(value is NSNumber, "A date: \(value)")
                }
            }
        }
    }
}
