import CloudKit
import SwiftUI
import Security
import Synchronization
import UserNotifications
import XCTest
@testable import TokenroomMobile

final class MobileStoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_337_600)
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        suites.forEach { UserDefaults(suiteName: $0)?.removePersistentDomain(forName: $0) }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        suites = []
        folders = []
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let name = "tokenroom.tests.\(Self.self).\(UUID().uuidString)"
        suites.append(name)
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    @MainActor
    private func makeStore(defaults: UserDefaults, folder: URL, platformEffects: MobilePlatformEffects = .inert) -> MobileStore {
        MobileStore(
            defaults: defaults,
            containerIdentifier: nil,
            keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in XCTFail("This fixture must not schedule a real notification") },
            platformEffects: platformEffects, launchDefaults: defaults,
            sessions: nil
        )
    }

    @MainActor
    func testInertPlatformAdapterPreservesRefreshPersistenceAndMockAlertDelivery() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let keychain = MobileFixtureKeychain()
        let schedules = Mutex(0)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keychain.keys,
            directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in schedules.withLock { $0 += 1 } },
            platformEffects: .inert, launchDefaults: defaults)
        XCTAssertTrue(store.allowsExternalEffects, "Explicit store tests execute collection and persistence")

        await store.refresh(force: true, now: now)
        XCTAssertEqual(store.lastRefresh, now)
        XCTAssertEqual(keychain.copyCount, Provider.allCases.filter(\.readsWithKey).count,
                       "The real refresh pass checks every provider through the injected missing-item Keychain")
        let saved = try XCTUnwrap(ReadingCache.load(from: folder.appendingPathComponent(ReadingCache.fileName)))
        XCTAssertEqual(saved.savedAt, now)
        XCTAssertTrue(saved.items.isEmpty)
        XCTAssertFalse(saved.isSample)

        let alert = UsageAlert(id: "isolated-platform-delivery", provider: "openrouter", kind: .threshold,
            level: 80, title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
        let accepted = await store.deliverAlerts([alert], now: now)
        XCTAssertEqual(accepted, [alert.id])
        XCTAssertEqual(schedules.withLock { $0 }, 1)
        XCTAssertEqual(AlertLedger.load(from: folder).sent[alert.id], now,
                       "A mocked accepted delivery still writes the real isolated acknowledgement")
        await store.scheduleBackgroundRefresh(now: now)
    }

    @MainActor
    func testPlatformEffectsRouteThroughInjectedHandlersWithoutDisablingRefresh() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let calls = Mutex<[String]>([])
        let effects = MobilePlatformEffects(
            setWatchConnectAvailable: { value in calls.withLock { $0.append("connect:\(value)") } },
            sendToWatch: { _ in calls.withLock { $0.append("watch") } },
            reloadWidgets: { calls.withLock { $0.append("widgets") } },
            applicationIsBackground: { calls.withLock { $0.append("application-state") }; return false },
            updateLiveActivities: { _, _, _, _ in calls.withLock { $0.append("activities") } },
            makeKeyFetchGate: { defaults in
                calls.withLock { $0.append("gate") }
                return KeyFetchGate(defaults: defaults, lockDirectory: nil)
            },
            scheduleBackgroundRefresh: { _ in calls.withLock { $0.append("background") } }
        )
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in XCTFail("No alert exists in this refresh") },
            platformEffects: effects, launchDefaults: defaults)
        await store.refresh(force: true, now: now)
        await store.scheduleBackgroundRefresh(now: now)
        let first = calls.withLock { $0 }
        for hook in ["connect:false", "gate", "watch", "widgets", "application-state", "activities", "background"] {
            XCTAssertEqual(first.filter { $0 == hook }.count, 1, "\(hook) must use the injected handler once")
        }
        let cache = try XCTUnwrap(ReadingCache.load(from: folder.appendingPathComponent(ReadingCache.fileName)))
        XCTAssertEqual(cache.savedAt, now)
        await store.refresh(force: true, now: now.addingTimeInterval(60))
        let second = calls.withLock { $0 }
        XCTAssertEqual(second.filter { $0 == "watch" }.count, 1, "An unchanged cache is not handed over again")
        XCTAssertEqual(second.filter { $0 == "widgets" }.count, 1, "An unchanged cache does not reload widgets")
        XCTAssertEqual(second.filter { $0 == "activities" }.count, 2, "Activity updates still follow complete refreshes")
    }

    @MainActor
    private func countingStore(defaults: UserDefaults, folder: URL, calls: EffectCalls, background: Bool = true) -> MobileStore {
        let effects = MobilePlatformEffects(
            setWatchConnectAvailable: { _ in }, sendToWatch: { _ in calls.append("watch") },
            reloadWidgets: { calls.append("widgets") }, applicationIsBackground: { background },
            updateLiveActivities: { _, _, _, _ in }, makeKeyFetchGate: { KeyFetchGate(defaults: $0, lockDirectory: nil) },
            scheduleBackgroundRefresh: { _ in }
        )
        return MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in XCTFail("No alert exists in this refresh") },
            platformEffects: effects, launchDefaults: defaults)
    }

    private func fromMac(checked: Date) -> ReadingCache {
        let provider = RelayProvider(
            id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: "live",
            checkedAt: checked, fetchedAt: checked, primaryWindowID: "weekly",
            windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 42, resetsAt: now.addingTimeInterval(3 * 86_400))]
        )
        return ReadingCache(savedAt: checked, isSample: false, items: [ReadingCache.Item(provider: provider, source: "Mac")])
    }

    @MainActor
    func testUnchangedHeartbeatsRenewTheWidgetsBeforeTheirTimelineFades() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        try fromMac(checked: now).save(to: url)
        let calls = EffectCalls()
        let store = countingStore(defaults: defaults, folder: folder, calls: calls)
        await store.refresh(force: true, now: now)
        let initialReloads = calls.all.filter { $0 == "widgets" }.count
        for beat in 1...6 {
            let date = now.addingTimeInterval(Double(beat) * 9 * 60)
            try fromMac(checked: date).save(to: url)
            await store.refresh(force: true, now: date)
        }
        XCTAssertEqual(calls.all.filter { $0 == "widgets" }.count - initialReloads, 1,
                       "New checks must reach the timeline even when every percentage stays the same")
    }

    @MainActor
    func testActivationAfterRelaunchReloadsChangesWithheldInTheBackground() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        try fromMac(checked: now).save(to: url)
        let calls = EffectCalls()
        let store = countingStore(defaults: defaults, folder: folder, calls: calls)
        await store.refresh(force: true, now: now)
        var update = fromMac(checked: now.addingTimeInterval(60))
        update.items[0].provider.windows[0].used = 43
        try update.save(to: url)
        await store.refresh(force: true, now: update.savedAt)
        let beforeActivation = calls.all.filter { $0 == "widgets" }.count
        let relaunched = countingStore(defaults: defaults, folder: folder, calls: calls, background: false)
        relaunched.becameActive(now: update.savedAt)
        XCTAssertEqual(calls.all.filter { $0 == "widgets" }.count, beforeActivation + 1,
                       "The file saved during suspension is not proof that widgets read it")
    }

    private func cloudContents(checked: Date) -> CloudRelay.Contents {
        let envelope = RelayEnvelope(producer: "mac", appVersion: "1", checkedAt: checked,
                                     providers: fromMac(checked: checked).items.map(\.provider))
        return .init(sources: [.init(id: "mac-fixture", kind: "mac", label: "Mac", modifiedAt: checked,
                                    envelope: envelope, needsNewerApp: false)], histories: [:])
    }

    @MainActor
    func testKnownCollectorsReadByNameStandWhenTheZoneReadRunsOutOfTime() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        let zoneHangs = Mutex(false)
        let initial = cloudContents(checked: now)
        let later = now.addingTimeInterval(10 * 60)
        var newer = cloudContents(checked: later)
        newer.sources[0].envelope?.providers[0].windows[0].used = 77
        let byName = CloudRelay.SourceRead(sources: newer.sources, missing: [])
        let names = Mutex<[[String]]>([])
        var effects = MobilePlatformEffects.inert
        effects.applicationIsBackground = { true }
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: .init(accountStatus: { .available }, contents: {
                if zoneHangs.withLock({ $0 }) { try await Task.sleep(for: .seconds(60)) }
                return initial
            }, sources: { ids in
                names.withLock { $0.append(ids) }
                return byName
            }))
        store.iCloudBudget = 0.05
        await store.refresh(force: true, includeKeys: false, now: now)
        XCTAssertNotEqual(store.reading(id: "claude")?.provider.windows.first?.used, 77)

        zoneHangs.withLock { $0 = true }
        await store.refresh(force: true, includeKeys: false, now: later)
        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 77)
        XCTAssertEqual(names.withLock { $0.last }, ["mac-fixture"])
        if case .failed = store.relayPhase { XCTFail("Readings read by name are not a connection failure") }
        let saved = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
        XCTAssertEqual(saved.relaySnapshot?.checkedAt, now, "Membership is still the last complete read's")
        XCTAssertEqual(saved.relaySnapshot?.sources.first?.envelope.providers.first?.windows.first?.used, 77)
        XCTAssertNotNil(saved.cloudReadAt)
    }

    @MainActor
    func testKnownCollectorsReadByNameStandWhenTheCompleteReadFailsWithoutAWait() async throws {
        for (failure, adopts) in [(CKError(.partialFailure), true),
                                  (CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 30.0]), false),
                                  (CKError(.serviceUnavailable), false),
                                  (CKError(.notAuthenticated), false)] {
            let defaults = makeDefaults()
            let folder = try makeFolder()
            let fails = Mutex(false)
            let initial = cloudContents(checked: now)
            let later = now.addingTimeInterval(10 * 60)
            var newer = cloudContents(checked: later)
            newer.sources[0].envelope?.providers[0].windows[0].used = 77
            let byName = CloudRelay.SourceRead(sources: newer.sources, missing: [])
            var effects = MobilePlatformEffects.inert
            effects.applicationIsBackground = { true }
            let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
                directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
                sessions: nil, relayReads: .init(accountStatus: { .available }, contents: {
                    if fails.withLock({ $0 }) { throw failure }
                    return initial
                }, sources: { _ in byName }))
            await store.refresh(force: true, includeKeys: false, now: now)
            fails.withLock { $0 = true }
            await store.refresh(force: true, includeKeys: false, now: later)
            let used = store.reading(id: "claude")?.provider.windows.first?.used
            if adopts {
                XCTAssertEqual(used, 77, "iCloud answered for every known collector")
                if case .failed = store.relayPhase { XCTFail("Readings read by name are not a connection failure") }
            } else {
                XCTAssertNotEqual(used, 77, "A wait iCloud asked for, or a sign-out, is never read around: \(failure.code.rawValue)")
            }
        }
    }

    @MainActor
    func testCollectorAWidgetConfirmedGoneStaysGoneWhenTheAppsReadFails() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        var contents = cloudContents(checked: now)
        var second = contents.sources[0]
        second.id = "mac-second"
        second.envelope?.providers[0].id = "cursor"
        contents.sources.append(second)
        let initial = contents
        let available = Mutex(true)
        var effects = MobilePlatformEffects.inert
        effects.applicationIsBackground = { true }
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: .init(accountStatus: { .available }, contents: {
                guard available.withLock({ $0 }) else { throw CKError(.networkUnavailable) }
                return initial
            }))
        await store.refresh(force: true, includeKeys: false, now: now)
        XCTAssertNotNil(store.reading(id: "cursor"))

        let widgetCheck = now.addingTimeInterval(5 * 60)
        var widget = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
        let snapshot = try XCTUnwrap(widget.relaySnapshot)
        let read = CloudRelay.SourceRead(sources: [initial.sources[0]], missing: ["mac-second"])
        widget.relaySnapshot = .init(checkedAt: snapshot.checkedAt, sources: snapshot.sources.filter { $0.id != "mac-second" },
                                     removed: RelaySourceRefresh.removals(of: snapshot, after: read, now: widgetCheck))
        widget.items.removeAll { $0.sourceID == "mac-second" }
        widget.savedAt = widgetCheck
        widget.cloudReadAt = widgetCheck
        try widget.save(to: url)

        available.withLock { $0 = false }
        await store.refresh(force: true, includeKeys: false, now: widgetCheck.addingTimeInterval(60))
        XCTAssertNil(store.reading(id: "cursor"))
        let saved = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
        XCTAssertEqual(saved.relaySnapshot?.sources.map(\.id), ["mac-fixture"])
    }

    @MainActor
    func testWidgetCloudReadSurvivesAFailedRefreshInALivingApp() async throws {
        for removesRemote in [false, true] {
            let defaults = makeDefaults()
            defaults.set([Provider.openrouter.rawValue], forKey: MobileStore.Keys.keyedProviders)
            let folder = try makeFolder()
            let url = folder.appendingPathComponent(ReadingCache.fileName)
            let initial = cloudContents(checked: now)
            let available = Mutex(true)
            var effects = MobilePlatformEffects.inert
            effects.applicationIsBackground = { true }
            let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
                directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
                sessions: nil, relayReads: .init(accountStatus: { .available }, contents: {
                    guard available.withLock({ $0 }) else { throw CKError(.networkUnavailable) }
                    return initial
                }))
            await store.refresh(force: true, includeKeys: false, now: now)

            let widgetCheck = now.addingTimeInterval(5 * 60)
            var widget = fromMac(checked: widgetCheck)
            widget.items[0].provider.windows[0].used = 84
            widget.items[0].sourceID = "mac-fixture"
            if removesRemote { widget.items = [] }
            widget.cloudReadAt = widgetCheck
            widget.relaySnapshot = .init(checkedAt: widgetCheck, sources: removesRemote ? [] : [.init(.init(
                id: "mac-fixture", label: "Mac", envelope: .init(producer: "mac", appVersion: "1",
                    checkedAt: widgetCheck, providers: widget.items.map(\.provider)), kind: .mac
            ))])
            let local = RelayProvider(id: "openrouter", name: "OpenRouter", shortName: "OpenRouter", monogram: "O", tint: "#777777",
                state: "live", checkedAt: widgetCheck, windows: [.init(id: "quota", kind: "monthly", title: "Monthly", used: 20)])
            widget.localSource = .init(.init(id: store.sourceID, label: MobileStore.localLabel,
                envelope: .init(producer: "iphone", appVersion: "1", checkedAt: widgetCheck, providers: [local]), kind: .thisPhone))
            widget.items.append(.init(provider: local, source: MobileStore.localLabel, origin: .thisPhone, sourceID: store.sourceID))
            XCTAssertTrue(try PhoneCacheAccess.save(widget, at: url, defaults: defaults,
                                                    generation: PhoneCacheAccess.generation(in: defaults)))
            available.withLock { $0 = false }

            let resumed = widgetCheck.addingTimeInterval(60)
            store.becameActive(now: resumed)
            await store.refresh(force: true, includeKeys: false, now: resumed)

            XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, removesRemote ? nil : 84)
            XCTAssertEqual(store.reading(id: "openrouter")?.provider.windows.first?.used, 20)
            let retained = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
            XCTAssertEqual(retained.items.first { $0.id == "claude" }?.provider.windows.first?.used, removesRemote ? nil : 84)
            XCTAssertEqual(retained.localSource?.envelope.providers.first?.id, "openrouter")
            XCTAssertEqual(retained.cloudReadAt, widgetCheck)
            if case .failed = store.relayPhase {} else { XCTFail("The connection failure must remain visible") }
        }
    }

    @MainActor
    func testOnlyAConfirmedSilenceIsBlamedOnTheMac() {
        var reading = MobileStore.Reading(ReadingCache.Item(provider: fromMac(checked: now).items[0].provider, source: "Mac", origin: .mac))
        reading.collectorSeenAt = now.addingTimeInterval(-3 * 3600)
        let later = now
        XCTAssertTrue(reading.collectorIsSilent(at: later))
        reading.cloudConfirmedAt = now.addingTimeInterval(-3 * 3600 + 600)
        XCTAssertFalse(reading.silenceIsConfirmed, "An iPhone that last read iCloud ten minutes after the Mac's update can't say the Mac stopped")
        reading.cloudConfirmedAt = nil
        XCTAssertFalse(reading.silenceIsConfirmed, "Without a good iCloud read nothing is confirmed")
        reading.cloudConfirmedAt = now.addingTimeInterval(-60)
        XCTAssertTrue(reading.silenceIsConfirmed, "A good read an hour after the Mac's last update confirms it")
        reading.origin = .thisPhone
        XCTAssertFalse(reading.collectorIsSilent(at: later), "This iPhone's own readings never blame a collector")
    }

    @MainActor
    func testAnOlderCloudCopyCannotPutAWidgetsNewerReadingBackOnScreen() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        let shownToActivity = Mutex<[Double]>([])
        var effects = MobilePlatformEffects.inert
        effects.updateLiveActivities = { providers, _, _, _ in
            if let used = providers.first(where: { $0.id == "claude" })?.windows.first?.used {
                shownToActivity.withLock { $0.append(used) }
            }
        }
        let initial = cloudContents(checked: now)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: .init(accountStatus: { .available }, contents: { initial }))
        await store.refresh(force: true, includeKeys: false, now: now)
        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 42)

        let widgetCheck = now.addingTimeInterval(5 * 60)
        var widget = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
        widget.savedAt = widgetCheck
        widget.relaySnapshot?.sources[0].envelope.checkedAt = widgetCheck
        widget.relaySnapshot?.sources[0].envelope.providers[0].checkedAt = widgetCheck
        widget.relaySnapshot?.sources[0].envelope.providers[0].windows[0].used = 84
        widget.items[0].provider.checkedAt = widgetCheck
        widget.items[0].provider.windows[0].used = 84
        _ = try PhoneCacheAccess.commit(widget, at: url, defaults: defaults,
                                        generation: PhoneCacheAccess.generation(in: defaults), now: widgetCheck)

        let lagging = widgetCheck.addingTimeInterval(60)
        await store.refresh(force: true, includeKeys: false, now: lagging)

        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 84, "The row shows the newer reading")
        XCTAssertEqual(shownToActivity.withLock { $0.last }, 84, "The Live Activity gets the newer reading")
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.items.first?.provider.windows.first?.used, 84,
                       "Disk keeps the newer reading")
    }

    @MainActor
    func testNewCloudReadOverridesOlderWidgetSnapshotIncludingRemovals() async throws {
        for removesRemote in [false, true] {
            let defaults = makeDefaults()
            let folder = try makeFolder()
            let url = folder.appendingPathComponent(ReadingCache.fileName)
            let contents = Mutex(cloudContents(checked: now))
            let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
                directory: folder, connectOnIPhone: false, platformEffects: .inert, launchDefaults: defaults,
                sessions: nil, relayReads: .init(accountStatus: { .available }, contents: { contents.withLock { $0 } }))
            await store.refresh(force: true, includeKeys: false, now: now)
            let widgetCheck = now.addingTimeInterval(5 * 60)
            var widget = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
            widget.savedAt = widgetCheck
            widget.cloudReadAt = widgetCheck
            widget.relaySnapshot?.checkedAt = widgetCheck
            widget.items[0].provider.windows[0].used = 84
            widget.relaySnapshot?.sources[0].envelope.providers[0].windows[0].used = 84
            try widget.save(to: url)

            let currentCheck = widgetCheck.addingTimeInterval(60)
            var current = cloudContents(checked: currentCheck)
            current.sources[0].envelope?.providers[0].windows[0].used = 12
            if removesRemote { current.sources = [] }
            contents.withLock { $0 = current }
            await store.refresh(force: true, includeKeys: false, now: currentCheck)

            XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, removesRemote ? nil : 12)
            let saved = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
            XCTAssertEqual(saved.cloudReadAt, currentCheck)
            XCTAssertEqual(saved.relaySnapshot?.checkedAt, currentCheck)
            XCTAssertEqual(saved.relaySnapshot?.sources.isEmpty, removesRemote)
        }
    }

    @MainActor
    func testWidgetSnapshotFromAnotherAccountCannotReplaceLivingAppReadings() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        let initial = cloudContents(checked: now)
        let available = Mutex(true)
        var effects = MobilePlatformEffects.inert
        effects.applicationIsBackground = { true }
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: .init(accountStatus: { .available }, contents: {
                guard available.withLock({ $0 }) else { throw CKError(.networkUnavailable) }
                return initial
            }))
        await store.refresh(force: true, includeKeys: false, now: now)
        var otherAccount = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
        let later = now.addingTimeInterval(60)
        otherAccount.accountGeneration = "superseded-fixture-generation"
        otherAccount.cloudReadAt = later
        otherAccount.relaySnapshot?.checkedAt = later
        otherAccount.items[0].provider.windows[0].used = 84
        otherAccount.relaySnapshot?.sources[0].envelope.providers[0].windows[0].used = 84
        try otherAccount.save(to: url)
        available.withLock { $0 = false }
        store.becameActive(now: later)
        await store.refresh(force: true, includeKeys: false, now: later)

        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 42)
        let saved = try XCTUnwrap(PhoneCacheAccess.load(at: url, defaults: defaults))
        XCTAssertNil(saved.accountGeneration)
        XCTAssertEqual(saved.cloudReadAt, now)
    }

    @MainActor
    func testCloudReadAppearsBeforeASlowKeyLookupCompletes() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let release = DispatchSemaphore(value: 0)
        let blocked = Mutex(false)
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.slow-lookup.", keychain: .init(
            copy: { _ in
                let first = blocked.withLock { value in let first = !value; value = true; return first }
                if first { release.wait() }
                return (errSecItemNotFound, nil)
            }, add: { _ in errSecInteractionNotAllowed }, update: { _, _ in errSecInteractionNotAllowed },
            delete: { _ in errSecItemNotFound }
        ))
        let shown = expectation(description: "The relay reading was presented")
        shown.assertForOverFulfill = false
        var effects = MobilePlatformEffects.inert
        effects.updateLiveActivities = { providers, _, _, _ in
            if providers.contains(where: { $0.id == "claude" }) { shown.fulfill() }
        }
        let contents = cloudContents(checked: now)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: .init(accountStatus: { .available }, contents: { contents }))
        let refresh = Task { await store.refresh(force: true, now: now) }
        await fulfillment(of: [shown], timeout: 3)
        XCTAssertTrue(store.isRefreshing, "Key lookup is still blocked")
        XCTAssertEqual(store.readings.map(\.id), ["claude"])
        release.signal()
        await refresh.value
        let saved = try XCTUnwrap(ReadingCache.load(from: folder.appendingPathComponent(ReadingCache.fileName)))
        XCTAssertEqual(saved.cloudReadAt, now)
    }

    @MainActor
    func testBlockedCredentialDiscoveryDoesNotHoldLaterCloudReadsOrStackPhysicalLookups() async throws {
        for blocksSession in [false, true] {
            let defaults = makeDefaults()
            let folder = try makeFolder()
            let release = DispatchSemaphore(value: 0)
            let copies = Mutex(0)
            let started = expectation(description: "Credential discovery began")
            let operations = KeychainOperations(copy: { _ in
                let first = copies.withLock { $0 += 1; return $0 == 1 }
                if first { started.fulfill(); release.wait() }
                return (errSecInteractionNotAllowed, nil)
            }, add: { _ in errSecInteractionNotAllowed }, update: { _, _ in errSecInteractionNotAllowed },
               delete: { _ in errSecItemNotFound })
            let provider: Provider = blocksSession ? .openai : .openrouter
            defaults.set("phone-fixture", forKey: MobileStore.Keys.sourceID)
            defaults.set([provider.rawValue], forKey: blocksSession ? MobileStore.Keys.sessionProviders : MobileStore.Keys.keyedProviders)
            let local = RelayProvider(provider: provider, status: .loading, checkedAt: now)
            var cached = fromMac(checked: now)
            cached.localSource = .init(.init(id: "phone-fixture", label: MobileStore.localLabel,
                envelope: .init(producer: "iphone", appVersion: "1", checkedAt: now, providers: [local]), kind: .thisPhone))
            try cached.save(to: folder.appendingPathComponent(ReadingCache.fileName))
            let cloudReads = Mutex(0)
            let initial = cloudContents(checked: now)
            var newer = cloudContents(checked: now.addingTimeInterval(60))
            newer.sources[0].envelope?.providers[0].windows[0].used = 84
            let nextContents = newer
            let sessions = blocksSession ? PhoneSessionStore(accessGroup: "fixture.shared", keychain: operations) : nil
            let keys = blocksSession ? MobileFixtureKeychain().keys : APIKeyStore(servicePrefix: "app.tokenroom.tests.blocked-discovery.", keychain: operations)
            let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keys,
                directory: folder, connectOnIPhone: blocksSession, platformEffects: .inert, launchDefaults: defaults,
                sessions: sessions, relayReads: .init(accountStatus: { .available }, contents: {
                    cloudReads.withLock { $0 += 1; return $0 == 1 ? initial : nextContents }
                }), credentialDiscoveryBudget: 0.03)
            let first = Task { await store.refresh(force: true, now: now) }
            await fulfillment(of: [started], timeout: 2)
            let firstFinished = await TimeLimit.run(0.2, otherwise: false) { await first.value; return true }
            XCTAssertTrue(firstFinished, "Discovery must yield within its own budget")
            let next = Task { await store.refresh(force: true, now: now.addingTimeInterval(60)) }
            let nextFinished = await TimeLimit.run(0.2, otherwise: false) { await next.value; return true }
            XCTAssertTrue(nextFinished, "Another cloud pass must not queue behind blocked Keychain work")
            XCTAssertEqual(cloudReads.withLock { $0 }, 2)
            XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 84)
            XCTAssertTrue(store.localProviders.contains(provider), "A timed-out lookup is not a sign-out")
            XCTAssertEqual(copies.withLock { $0 }, 1, "Retries join the physical lookup already in flight")
            release.signal()
            await first.value
            await next.value
        }
    }

    @MainActor
    func testUnreadableAPIKeyDiscoveryRetainsProviderUntilConfirmedRemoval() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let provider = Provider.anthropicOrg
        defaults.set("phone-fixture", forKey: MobileStore.Keys.sourceID)
        defaults.set([provider.rawValue], forKey: MobileStore.Keys.keyedProviders)
        let metadata = APIKeyStore.Metadata(last4: "demo", addedAt: now, region: "fixture", warning: "Fixture metadata")
        let encoded = try JSONEncoder().encode(metadata)
        let status = Mutex<OSStatus>(errSecInteractionNotAllowed)
        let secretReads = Mutex(0)
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.unreadable-key.", keychain: .init(copy: { query in
            guard query[kSecAttrService as String] as? String == "app.tokenroom.tests.unreadable-key." + provider.rawValue else {
                return (errSecItemNotFound, nil)
            }
            if query[kSecReturnData as String] as? Bool == true {
                secretReads.withLock { $0 += 1 }
                return (errSecInteractionNotAllowed, nil)
            }
            let result = status.withLock { $0 }
            return (result, result == errSecSuccess ? [kSecAttrGeneric as String: encoded] as CFDictionary : nil)
        }, add: { _ in XCTFail("Discovery must not write credentials"); return errSecInteractionNotAllowed },
           update: { _, _ in XCTFail("Discovery must not write credentials"); return errSecInteractionNotAllowed },
           delete: { _ in XCTFail("Discovery must not delete credentials"); return errSecInteractionNotAllowed }))
        let reading = RelayProvider(id: provider.rawValue, name: "Anthropic API", shortName: "Anthropic", monogram: "A", tint: "#777777",
            state: "live", checkedAt: now, windows: [.init(id: "quota", kind: "monthly", title: "Monthly", used: 42)])
        var cache = ReadingCache(savedAt: now, isSample: false, items: [.init(provider: reading, source: MobileStore.localLabel)])
        cache.localSource = .init(.init(id: "phone-fixture", label: MobileStore.localLabel,
            envelope: .init(producer: "iphone", appVersion: "1", checkedAt: now, providers: [reading]), kind: .thisPhone))
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        try cache.save(to: url)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keys,
            directory: folder, connectOnIPhone: false, platformEffects: .inert, launchDefaults: defaults, sessions: nil)

        await store.refresh(force: true, now: now)
        XCTAssertEqual(store.keyedProviders, [provider])
        XCTAssertEqual(store.reading(id: provider.rawValue)?.provider.windows.first?.used, 42)
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.localSource?.envelope.providers.map(\.id), [provider.rawValue])
        XCTAssertEqual(secretReads.withLock { $0 }, 0, "Unreadable metadata must skip this provider's fetch")
        let gate = KeyFetchGate(defaults: defaults, lockDirectory: nil)
        XCTAssertNil(gate.lastAttempt(provider), "Unreadable metadata must not consume a provider attempt")

        status.withLock { $0 = errSecSuccess }
        gate.recordAttempt(provider, at: now)
        await store.refresh(force: true, now: now.addingTimeInterval(60))
        XCTAssertEqual(keys.metadata(for: provider), metadata)
        XCTAssertEqual(store.keyedProviders, [provider])
        XCTAssertEqual(store.reading(id: provider.rawValue)?.provider.windows.first?.used, 42)

        status.withLock { $0 = errSecItemNotFound }
        await store.refresh(force: true, now: now.addingTimeInterval(120))
        XCTAssertTrue(store.keyedProviders.isEmpty)
        XCTAssertNil(store.reading(id: provider.rawValue))
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.localSource?.envelope.providers.count, 0)
    }

    @MainActor
    func testRecoveryFinishesBeforeANewValidationAndWidgetClaim() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        let provider = Provider.openrouter
        _ = try PhoneCredentials().begin([provider], at: url)
        let widget = KeyFetchGate(defaults: defaults, lockDirectory: folder)
        let old = try XCTUnwrap(widget.claim(provider, at: now.addingTimeInterval(-600)))
        old.finish()
        var effects = MobilePlatformEffects.inert
        effects.makeKeyFetchGate = { KeyFetchGate(defaults: $0, lockDirectory: folder) }
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.recovery.", keychain: .init(
            copy: { _ in (errSecItemNotFound, nil) }, add: { _ in errSecSuccess },
            update: { _, _ in errSecSuccess }, delete: { _ in errSecSuccess }))
        let contents = cloudContents(checked: now)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keys, directory: folder,
            connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults, sessions: nil,
            relayReads: .init(accountStatus: { .available }, contents: { contents }))
        XCTAssertNil(widget.lastAttempt(provider), "Recovery must finish before the next save can begin")
        let until = now.addingTimeInterval(600)
        let attempt = KeyValidationRevision.Attempt(credential: .init(key: "fixture", region: nil))
        let validation = MobileKeyValidation(provider: provider, attempt: attempt, result: .failure(.rateLimited(until: until)), checkedAt: now)
        try await store.saveKey("fixture", for: provider, region: nil, validation: validation, now: now)
        widget.restoreAttempt(old)
        widget.complete(old, result: .failure(.rateLimited(until: now.addingTimeInterval(1200))), at: now)
        XCTAssertEqual(widget.lastAttempt(provider), now)
        XCTAssertEqual(widget.blockedUntil(provider), until)
        XCTAssertNil(widget.claim(provider, at: until.addingTimeInterval(-1)))
        let allowed = try XCTUnwrap(widget.claim(provider, at: until))
        allowed.finish()
        let saved = try XCTUnwrap(ReadingCache.load(from: url))
        XCTAssertTrue(PhoneCacheAccess.accepts(saved, defaults: defaults, at: url))
        XCTAssertEqual(saved.items.first { $0.id == "claude" }?.provider.windows.first?.used, 42)
        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 42)
    }

    @MainActor
    func testLateDiscoveryCannotRestoreCredentialsRemovedWhileItWasBlocked() async throws {
        for removesSession in [false, true] {
            let defaults = makeDefaults()
            let folder = try makeFolder()
            let release = DispatchSemaphore(value: 0)
            let blocked = Mutex(false)
            let started = expectation(description: "Metadata lookup started")
            let provider: Provider = removesSession ? .openai : .openrouter
            let prefix = "app.tokenroom.tests.discovery-removal."
            let metadata = removesSession
                ? try JSONEncoder().encode(PhoneSessionMetadata(addedAt: now, state: .rejected, clientRefused: true))
                : try JSONEncoder().encode(APIKeyStore.Metadata(last4: "demo", addedAt: now, region: "fixture"))
            let operations = KeychainOperations(copy: { query in
                guard query[kSecAttrService as String] as? String == prefix + provider.rawValue,
                      query[kSecReturnAttributes as String] as? Bool == true else { return (errSecItemNotFound, nil) }
                let first = blocked.withLock { let first = !$0; $0 = true; return first }
                guard first else { return (errSecItemNotFound, nil) }
                started.fulfill()
                release.wait()
                return (errSecSuccess, [kSecAttrGeneric as String: metadata] as CFDictionary)
            }, add: { _ in errSecSuccess }, update: { _, _ in errSecSuccess }, delete: { _ in errSecSuccess })
            defaults.set([provider.rawValue], forKey: removesSession ? MobileStore.Keys.sessionProviders : MobileStore.Keys.keyedProviders)
            let keys = removesSession ? MobileFixtureKeychain().keys : APIKeyStore(servicePrefix: prefix, keychain: operations)
            let sessions = removesSession ? PhoneSessionStore(accessGroup: "fixture.shared", servicePrefix: prefix, keychain: operations) : nil
            let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keys,
                directory: folder, connectOnIPhone: removesSession, platformEffects: .inert, launchDefaults: defaults,
                sessions: sessions, credentialDiscoveryBudget: 0.03)
            await store.refresh(force: true, now: now)
            await fulfillment(of: [started], timeout: 5)
            XCTAssertTrue(blocked.withLock { $0 })
            if removesSession {
                try await store.removeSession(for: provider, now: now.addingTimeInterval(60))
            } else {
                try await store.removeKey(for: provider, now: now.addingTimeInterval(60))
            }
            XCTAssertFalse(store.localProviders.contains(provider))
            release.signal()
            await store.refresh(force: true, now: now.addingTimeInterval(120))
            XCTAssertFalse(store.localProviders.contains(provider), "A pre-removal metadata result cannot re-add the provider")
            XCTAssertFalse(store.refusedSessions.contains(provider), "Old rejection metadata cannot replace the newer credential state")
            let saved = try XCTUnwrap(PhoneCacheAccess.load(at: folder.appendingPathComponent(ReadingCache.fileName), defaults: defaults))
            XCTAssertFalse(saved.localSource?.envelope.providers.contains { $0.id == provider.rawValue } ?? true)
        }
    }

    @MainActor
    func testAccountChangeDuringBlockedDiscoveryCannotRestoreOldCloudReadings() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let release = DispatchSemaphore(value: 0)
        let firstCopy = Mutex(true)
        let cloudPresented = expectation(description: "Old account reading presented")
        cloudPresented.assertForOverFulfill = false
        let keys = APIKeyStore(servicePrefix: "app.tokenroom.tests.discovery-account.", keychain: .init(copy: { _ in
            if firstCopy.withLock({ let first = $0; $0 = false; return first }) { release.wait() }
            return (errSecItemNotFound, nil)
        }, add: { _ in errSecInteractionNotAllowed }, update: { _, _ in errSecInteractionNotAllowed }, delete: { _ in errSecItemNotFound }))
        var effects = MobilePlatformEffects.inert
        effects.updateLiveActivities = { providers, _, _, _ in
            if providers.contains(where: { $0.id == "claude" }) { cloudPresented.fulfill() }
        }
        let contents = Mutex(cloudContents(checked: now))
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: .init(accountStatus: { .available }, contents: { contents.withLock { $0 } }),
            credentialDiscoveryBudget: 0.2)
        let first = Task { await store.refresh(force: true, now: now) }
        await fulfillment(of: [cloudPresented], timeout: 2)
        contents.withLock { $0 = .init(sources: [], histories: [:]) }
        store.accountChanged()
        await first.value
        XCTAssertTrue(store.readings.isEmpty)
        await store.refresh(force: true, includeKeys: false, now: now.addingTimeInterval(60))
        release.signal()
        await store.refresh(force: true, now: now.addingTimeInterval(120))
        XCTAssertTrue(store.readings.isEmpty)
        let saved = try XCTUnwrap(PhoneCacheAccess.load(at: folder.appendingPathComponent(ReadingCache.fileName), defaults: defaults))
        XCTAssertTrue(saved.items.isEmpty)
        XCTAssertEqual(saved.accountGeneration, PhoneCacheAccess.generation(in: defaults))
        XCTAssertEqual(saved.relaySnapshot?.sources.isEmpty, true)
    }

    @MainActor
    func testActivationAndManualRefreshRecoverFromConnectionFailureButHonorServerWaits() async throws {
        for code in [CKError.Code.networkUnavailable, .requestRateLimited] {
            for manual in [true, false] {
                let defaults = makeDefaults()
                let folder = try makeFolder()
                let attempts = Mutex(0)
                let contents = cloudContents(checked: now)
                let reads = MobileRelayReads(accountStatus: {
                    let attempt = attempts.withLock { $0 += 1; return $0 }
                    if attempt == 1 { throw CKError(code, userInfo: code == .requestRateLimited ? [CKErrorRetryAfterKey: 90.0] : [:]) }
                    return .available
                }, contents: { contents })
                var effects = MobilePlatformEffects.inert
                effects.applicationIsBackground = { true }
                let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
                    directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
                    sessions: nil, relayReads: reads)
                await store.refresh(force: true, now: now)
                let retry = now.addingTimeInterval(1)
                if !manual { store.becameActive(now: retry) }
                await store.refresh(force: manual, manual: manual, now: retry)
                XCTAssertEqual(attempts.withLock { $0 }, code == .networkUnavailable ? 2 : 1)
                await store.refresh(force: true, now: now.addingTimeInterval(91))
                XCTAssertEqual(store.readings.map(\.id), ["claude"])
            }
        }
    }

    @MainActor
    func testServerRetryAfterStartsWhenTheSlowFailureArrives() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let attempts = Mutex(0)
        let reads = MobileRelayReads(accountStatus: {
            attempts.withLock { $0 += 1 }
            try await Task.sleep(for: .seconds(0.25))
            throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 0.5])
        }, contents: { XCTFail("The account check failed"); return .init(sources: [], histories: [:]) })
        let store = MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false, platformEffects: .inert, launchDefaults: defaults,
            sessions: nil, relayReads: reads)
        let started = Date.now
        await store.refresh(force: true)
        await store.refresh(force: true, includeKeys: false, manual: true, now: started.addingTimeInterval(0.6))
        XCTAssertEqual(attempts.withLock { $0 }, 1, "Half a second after the request began is still inside the response's Retry-After")
    }

    @MainActor
    func testHeartbeatsWithTheSameNumbersPeriodicallyRenewWidgetsAndWatchFromTheBackground() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let cacheURL = folder.appendingPathComponent(ReadingCache.fileName)
        try fromMac(checked: now).save(to: cacheURL)
        let calls = EffectCalls()
        let store = countingStore(defaults: defaults, folder: folder, calls: calls)
        for beat in 1...8 {
            let date = now.addingTimeInterval(Double(beat) * 30 * 60)
            try fromMac(checked: date.addingTimeInterval(-60)).save(to: cacheURL)
            await store.refresh(force: true, now: date)
        }
        XCTAssertEqual(calls.all.filter { $0 == "watch" }.count, 7)
        XCTAssertEqual(calls.all.filter { $0 == "widgets" }.count, 4)
    }

    @MainActor
    func testHeartbeatsFromAMacWithAFastClockPeriodicallyRenewWidgetsAndWatch() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let cacheURL = folder.appendingPathComponent(ReadingCache.fileName)
        try fromMac(checked: now.addingTimeInterval(6 * 60)).save(to: cacheURL)
        let calls = EffectCalls()
        let store = countingStore(defaults: defaults, folder: folder, calls: calls)
        for beat in 1...8 {
            let date = now.addingTimeInterval(Double(beat) * 30 * 60)
            try fromMac(checked: date.addingTimeInterval(6 * 60)).save(to: cacheURL)
            await store.refresh(force: true, now: date)
        }
        XCTAssertEqual(calls.all.filter { $0 == "watch" }.count, 8)
        XCTAssertEqual(calls.all.filter { $0 == "widgets" }.count, 4)
        XCTAssertEqual(store.readings.first?.provider.state, "live")
    }

    @MainActor
    func testAReadingLiveAgainWithTheSameNumbersReloadsWidgetsAndReachesTheWatch() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let cacheURL = folder.appendingPathComponent(ReadingCache.fileName)
        try fromMac(checked: now).save(to: cacheURL)
        WidgetReloadSchedule.record(fromMac(checked: now), at: now, in: defaults)
        let calls = EffectCalls()
        let store = countingStore(defaults: defaults, folder: folder, calls: calls)
        await store.refresh(force: true, now: now.addingTimeInterval(70 * 60))
        XCTAssertEqual(calls.all, [], "Saved stale, as widgets already draw it")
        let woke = now.addingTimeInterval(90 * 60)
        try fromMac(checked: woke).save(to: cacheURL)
        await store.refresh(force: true, now: woke)
        let made = calls.all
        XCTAssertEqual(made.filter { $0 == "watch" }, ["watch"], "The Watch still shows it stale")
        XCTAssertEqual(made.filter { $0 == "widgets" }, ["widgets"], "Worth a reload from the background")
    }

    @MainActor
    func testSharedAccountInvalidationCannotStampOldMemoryWithTheNewGeneration() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        let provider = RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757",
            state: "live", checkedAt: now, primaryWindowID: "weekly",
            windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: 42)])
        try ReadingCache(savedAt: now, isSample: false, items: [.init(provider: provider, source: "Mac")]).save(to: url)
        let store = makeStore(defaults: defaults, folder: folder)
        await store.refresh(force: true, now: now)
        XCTAssertEqual(store.readings.map(\.id), ["claude"])

        PhoneCacheAccess.invalidate(in: defaults)
        store.setBudget(50, for: .deepseek)
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.items, [])

        store.accountChanged()
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.items, [])
        PhoneCacheAccess.invalidate(in: defaults)
        store.setBudget(60, for: .deepseek)
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.items, [])
    }

    @MainActor
    func testSampleModeShowsLabelledSamplesAndSavesThemForWidgets() throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: MobileStore.Keys.sampleMode)
        let folder = try makeFolder()
        let store = makeStore(defaults: defaults, folder: folder)

        XCTAssertTrue(store.sampleMode)
        XCTAssertEqual(store.relayPhase, .unavailable, "No iCloud container")
        XCTAssertEqual(Set(store.readings.map(\.id)), Set(SampleData.cache().items.map(\.id)))
        XCTAssertTrue(store.readings.allSatisfy { $0.source == SampleData.sourceLabel })
        XCTAssertEqual(store.sourceSummary, SampleData.sourceLabel)
        XCTAssertNotNil(store.reading(id: "claude")?.history["weekly"])
        XCTAssertTrue(store.disconnected.isEmpty)

        let saved = try XCTUnwrap(ReadingCache.load(from: folder.appendingPathComponent(ReadingCache.fileName)))
        XCTAssertTrue(saved.isSample, "Widgets show the same samples, labelled")
        XCTAssertEqual(saved.items.map(\.id), store.readings.map(\.id))
    }

    @MainActor
    func testALaunchThatCantReadICloudKeepsTheOtherDevicesReadings() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let fromMac = RelayProvider(
            id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: "live",
            checkedAt: now, fetchedAt: now, primaryWindowID: "weekly",
            windows: [RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 42, resetsAt: now.addingTimeInterval(86_400))]
        )
        let cacheURL = folder.appendingPathComponent(ReadingCache.fileName)
        try ReadingCache(savedAt: now, isSample: false, items: [ReadingCache.Item(provider: fromMac, source: "Mac")]).save(to: cacheURL)

        let store = makeStore(defaults: defaults, folder: folder)
        await store.refresh(force: true, now: now.addingTimeInterval(60))
        XCTAssertEqual(store.readings.map(\.id), ["claude"], "The Mac's reading stays until iCloud answers")
        XCTAssertEqual(store.readings.first?.source, "Mac")
        let saved = try XCTUnwrap(ReadingCache.load(from: cacheURL))
        XCTAssertEqual(saved.items.map(\.id), ["claude"], "Widgets and the Watch keep it too")
    }

    @MainActor
    func testLeavingSampleModeWithNothingConnectedShowsNothing() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: MobileStore.Keys.sampleMode)
        let folder = try makeFolder()
        let store = makeStore(defaults: defaults, folder: folder)
        store.sampleMode = false
        XCTAssertFalse(defaults.bool(forKey: MobileStore.Keys.sampleMode))
        XCTAssertTrue(store.readings.isEmpty)

        await store.refresh(force: true)
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertTrue(store.keyedProviders.isEmpty)
        XCTAssertEqual(store.relayStatusText, "Not available in this build")
        XCTAssertNotNil(store.lastRefresh)
        XCTAssertEqual(ReadingCache.load(from: folder.appendingPathComponent(ReadingCache.fileName))?.isSample, false, "Widgets stop showing samples")
    }

    @MainActor
    func testBudgetsAreInDollarsUntilABalanceSaysOtherwise() throws {
        let store = makeStore(defaults: makeDefaults(), folder: try makeFolder())
        XCTAssertEqual(store.budgetUnit(for: .deepseek), "usd")
        XCTAssertEqual(store.budgetUnit(for: .moonshot), "usd")
        XCTAssertNil(store.budget(for: .deepseek))
    }

    @MainActor
    func testInvalidBudgetPreservesTheSavedAmountUntilExplicitlyCleared() throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let store = makeStore(defaults: defaults, folder: folder)
        store.setBudget(50, for: .deepseek)
        for invalid in [0.0, -1, .infinity, .nan] {
            store.setBudget(invalid, for: .deepseek)
            XCTAssertEqual(store.budget(for: .deepseek), 50)
        }
        XCTAssertEqual(makeStore(defaults: defaults, folder: folder).budget(for: .deepseek), 50)
        store.setBudget(nil, for: .deepseek)
        XCTAssertNil(store.budget(for: .deepseek))
    }

    @MainActor
    func testRetainedReadingsAgeWhileTheUsagePageStaysOpen() async throws {
        let folder = try makeFolder()
        let checked = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let provider = RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", state: "live",
            checkedAt: checked, primaryWindowID: "weekly", windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: 42)])
        try ReadingCache(savedAt: checked, isSample: false, items: [.init(provider: provider, source: "Mac")])
            .save(to: folder.appendingPathComponent(ReadingCache.fileName))
        let store = makeStore(defaults: makeDefaults(), folder: folder)
        await store.refresh(force: true, now: checked)
        XCTAssertEqual(store.readings.first?.provider.state, "live")
        store.ageReadings(at: checked.addingTimeInterval(3601))
        XCTAssertEqual(store.readings.first?.provider.state, "stale")
        XCTAssertEqual(store.lastChecked, checked, "Aging does not invent a successful check")
        store.ageReadings(at: checked.addingTimeInterval(7 * 86_400 + 1))
        XCTAssertTrue(store.readings.isEmpty)
    }

    @MainActor
    func testKeepCurrentRefreshesAfterEachWaitUntilCancelled() async throws {
        let store = makeStore(defaults: makeDefaults(), folder: try makeFolder())
        let waits = Mutex(0)
        XCTAssertNil(store.lastRefresh)
        await store.keepCurrent(interval: 120) { interval in
            XCTAssertEqual(interval, 120)
            let count = waits.withLock { value in
                value += 1
                return value
            }
            if count == 3 { throw CancellationError() }
        }
        XCTAssertEqual(waits.withLock { $0 }, 3, "Two waits each followed by a refresh, then the cancelled one")
        XCTAssertNotNil(store.lastRefresh)
        XCTAssertNil(store.oldestLiveChecked, "No readings: nothing to say how current they are")
    }

    @MainActor
    func testAlertChoicesMadeOnTheIPhoneAreStampedAndKept() throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let store = makeStore(defaults: defaults, folder: folder)
        XCTAssertNil(store.alertPreferences.updatedAt)
        store.alertPreferences.lowBalance = false
        XCTAssertNotNil(store.alertPreferences.updatedAt, "Stamped, so the newer copy wins against a Mac's")
        XCTAssertFalse(defaults.bool(forKey: MobileStore.Keys.alertPreferencesShared), "Waiting to reach iCloud")
        XCTAssertEqual(makeStore(defaults: defaults, folder: folder).alertPreferences, store.alertPreferences)
    }

    @MainActor
    func testQuietHoursFollowThisIPhoneOnlyWhenItsZoneChanges() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        var elsewhere = AlertPreferences()
        elsewhere.timeZoneID = TimeZone.current.identifier == "Pacific/Auckland" ? "Europe/Madrid" : "Pacific/Auckland"
        defaults.set(try JSONEncoder().encode(elsewhere), forKey: MobileStore.Keys.alertPreferences)

        let store = makeStore(defaults: defaults, folder: folder)
        await store.refresh(force: true)
        XCTAssertEqual(store.alertPreferences.timeZoneID, TimeZone.current.identifier, "The shared choices take this iPhone's zone")
        XCTAssertNil(store.alertPreferences.updatedAt, "Not a change of choices")

        defaults.set(try JSONEncoder().encode(elsewhere), forKey: MobileStore.Keys.alertPreferences)
        let again = makeStore(defaults: defaults, folder: folder)
        await again.refresh(force: true)
        XCTAssertEqual(again.alertPreferences.timeZoneID, elsewhere.timeZoneID, "Two iPhones don't take turns rewriting it")
    }

    @MainActor
    func testABudgetShowsOnASavedReadingAtOnce() throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let checked = Date()
        let balance = QuotaWindow(id: "balance-cny", kind: .pool, title: "Balance", usedPercent: 0, resetsAt: nil, amount: QuotaAmount(remaining: 12.4, unit: "cny"), metered: false)
        let snapshot = QuotaSnapshot(provider: .deepseek, usedPercent: 0, resetsAt: nil, fetchedAt: checked, primaryTitle: "Balance", windows: [balance])
        let saved = RelayProvider(provider: .deepseek, status: .live(snapshot.applyingBudget(50)), checkedAt: checked)
        try ReadingCache(savedAt: checked, isSample: false, items: [ReadingCache.Item(provider: saved, source: MobileStore.localLabel)])
            .save(to: folder.appendingPathComponent(ReadingCache.fileName))
        defaults.set([Provider.deepseek.rawValue], forKey: MobileStore.Keys.keyedProviders)

        let store = makeStore(defaults: defaults, folder: folder)
        XCTAssertEqual(store.budgetUnit(for: .deepseek), "cny", "From the saved reading, before this launch reads it")
        store.setBudget(100, for: .deepseek)
        let window = try XCTUnwrap(store.reading(id: Provider.deepseek.rawValue)?.provider.windows.first)
        XCTAssertEqual(window.used, 87.6, accuracy: 0.001, "12.40 left of 100")
        XCTAssertEqual(window.amount?.limit, 100)
    }

    func testLiveActivityResetRetainsMeasurementAndSuppressesHeadlineAndPace() throws {
        let original = SessionActivityAttributes.ContentState(used: 96, resetsAt: now, isStale: false, warnedRunsOut: true)
        let decoded = try RelayEnvelope.decoder.decode(SessionActivityAttributes.ContentState.self, from: RelayEnvelope.encoder.encode(original))
        XCTAssertNil(decoded.awaitingReading, "Activities created before this field remain readable")
        let pending = decoded.shown(isStale: false, now: now)
        XCTAssertEqual(pending.used, 96)
        XCTAssertEqual(pending.percentText, "—")
        XCTAssertTrue(pending.isStale)
        XCTAssertEqual(pending.warnedRunsOut, true)
        let attributes = SessionActivityAttributes(providerID: "claude", providerName: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757", windowID: "session", windowTitle: "5-hour", windowSeconds: 5 * 3600)
        XCTAssertNil(attributes.paceMark(for: pending))
        var future = original
        future.resetsAt = now.addingTimeInterval(3600)
        XCTAssertEqual(future.shown(isStale: false, now: now).used, 96)
        XCTAssertEqual(future.shown(isStale: false, now: now).percentText, "96%")
        XCTAssertEqual(future.shown(isStale: true, now: now).percentText, "—", "ActivityKit stale dates also produce a pending reading")
        XCTAssertEqual(future.shown(isStale: true, now: now).used, 96)
    }

    func testPinnedWidgetNeverSubstitutesAnAbsentOrExpiredProvider() {
        func reading(_ id: String, age: TimeInterval) -> ReadingCache.Item {
            .init(provider: RelayProvider(id: id, name: id, shortName: id, monogram: "X", tint: "#000000", state: "live", checkedAt: now.addingTimeInterval(-age), primaryWindowID: "weekly", windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: 40)]), source: "Mac")
        }
        let cache = ReadingCache(savedAt: now, isSample: false, items: [reading("cursor", age: 0), reading("claude", age: 7 * 86_400 + 1)])
        let pinned = ReadingsEntry.make(cache, choice: .claude, date: now)
        XCTAssertTrue(pinned.items.isEmpty)
        XCTAssertEqual(pinned.unavailableProvider, .claude)
        XCTAssertNil(pinned.checkedAt)
        XCTAssertEqual(ReadingsEntry.make(cache, choice: .automatic, date: now).items.first?.id, "cursor")
        XCTAssertEqual(ReadingsEntry.make(cache, choice: .cursor, date: now).items.first?.id, "cursor")
        XCTAssertNil(ReadingsEntry.make(cache, choice: .cursor, date: now).unavailableProvider)
        XCTAssertEqual(ReadingsEntry.make(nil, choice: .claude, date: now).unavailableProvider, .claude)
        XCTAssertTrue(ReadingsEntry.make(cache, choice: .openai, date: now).items.isEmpty)
    }

    func testEveryProviderIconIsSmallEnoughForAWidget() throws {
        var checked = 0
        for provider in Provider.allCases {
            guard let name = provider.assetName else { continue }
            let image = try XCTUnwrap(UIImage(named: name), "\(provider.rawValue): \(name) missing from bundle")
            let fitted = ProviderMark.fitted(image)
            XCTAssertLessThanOrEqual(max(fitted.size.width, fitted.size.height), ProviderMark.longestSide + 0.5, name)
            XCTAssertEqual(fitted.size.width / fitted.size.height, image.size.width / image.size.height, accuracy: 0.02, "\(name) keeps its shape")
            checked += 1
        }
        XCTAssertEqual(checked, Provider.allCases.filter { $0.assetName != nil }.count)
    }

    func testWidgetRouteURLOpensGrokExtraWhenOnDemandLeads() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let weekly = RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 20, resetsAt: now.addingTimeInterval(4 * 86_400))
        let extra = RelayWindow(id: "on-demand", kind: "pool", title: "On-demand", used: 95, resetsAt: now.addingTimeInterval(3_600))
        let provider = RelayProvider(
            id: Provider.grok.rawValue,
            name: Provider.grok.displayName,
            shortName: Provider.grok.shortName,
            monogram: Provider.grok.monogram,
            tint: Provider.grok.tintHex,
            state: "live",
            message: nil,
            checkedAt: now,
            fetchedAt: now,
            plan: nil,
            primaryWindowID: "weekly",
            windows: [weekly, extra]
        )
        let extraLeads = ReadingCache.Item(provider: provider, source: "mac", history: [:])
        XCTAssertEqual(UsageWidgetView.routeURL(for: extraLeads, at: now), DeepLink.provider(XSubscription.extraRoute).url)

        var weeklyLeading = provider
        weeklyLeading.windows = [
            RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 95, resetsAt: now.addingTimeInterval(3_600)),
            RelayWindow(id: "on-demand", kind: "pool", title: "On-demand", used: 10, resetsAt: now.addingTimeInterval(4 * 86_400)),
        ]
        let weeklyLeads = ReadingCache.Item(provider: weeklyLeading, source: "mac", history: [:])
        XCTAssertEqual(UsageWidgetView.routeURL(for: weeklyLeads, at: now), DeepLink.provider(Provider.grok.rawValue).url)

        var sharedPlan = provider
        sharedPlan.sharedXConnections = XSubscription.connections.map(\.rawValue)
        sharedPlan.windows = [
            RelayWindow(id: "weekly", kind: "weekly", title: "Weekly", used: 20, resetsAt: now.addingTimeInterval(4 * 86_400)),
            RelayWindow(id: "on-demand", kind: "pool", title: "On-demand", used: 100, resetsAt: now.addingTimeInterval(3_600)),
        ]
        let sharedCache = ReadingCache(savedAt: now, isSample: false, items: [ReadingCache.Item(provider: sharedPlan, source: "mac", history: [:])])
        let pinnedCursor = ReadingsEntry.make(sharedCache, choice: .cursor, date: now)
        let pinnedItem = try XCTUnwrap(pinnedCursor.items.first)
        XCTAssertEqual(
            UsageWidgetView.routeURL(for: pinnedItem, at: now),
            DeepLink.provider(Provider.grok.rawValue).url,
            "A widget pinned to Cursor under a shared X plan must keep the weekly plan route even when Extra is at 100%"
        )
    }

    @MainActor
    func testArrangingProvidersReloadsWidgetsOnceAndLeavingTheAppDoesntLoseIt() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let reloads = Mutex(0)
        var effects = MobilePlatformEffects.inert
        effects.reloadWidgets = { reloads.withLock { $0 += 1 } }
        let store = makeStore(defaults: defaults, folder: folder, platformEffects: effects)
        store.widgetArrangementSettle = .milliseconds(40)
        store.widgetArrangement = store.widgetArrangement.setting("claude", shown: false)
        store.widgetArrangement = store.widgetArrangement.setting("cursor", shown: false)
        XCTAssertEqual(WidgetArrangement.load(from: defaults).hidden, ["claude", "cursor"], "Saved at once")
        XCTAssertEqual(reloads.withLock { $0 }, 0, "Not reloaded for each")
        store.flushWidgetReloads()
        XCTAssertEqual(reloads.withLock { $0 }, 1, "Leaving the app sends the reload that was waiting")
        store.flushWidgetReloads()
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(reloads.withLock { $0 }, 1, "And only that one")
        store.widgetArrangement = store.widgetArrangement.setting("claude", shown: true)
        let settleDeadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < settleDeadline, reloads.withLock({ $0 }) < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(reloads.withLock { $0 }, 2, "Left alone, it goes out by itself")
    }

    func testWidgetsShowTheProvidersSwitchedOnInTheUsersOrder() {
        func reading(_ id: String, used: Double) -> ReadingCache.Item {
            .init(provider: RelayProvider(id: id, name: id, shortName: id, monogram: "X", tint: "#000000", state: "live", checkedAt: now, primaryWindowID: "weekly", windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: used)]), source: "Mac")
        }
        let cache = ReadingCache(savedAt: now, isSample: false, items: [reading("zai", used: 100), reading("cursor", used: 90), reading("claude", used: 50), reading("openai", used: 20)])
        func ids(_ choice: ProviderOption, _ arrangement: WidgetArrangement) -> [String] {
            ReadingsEntry.make(cache, choice: choice, arrangement: arrangement, date: now).items.map(\.id)
        }
        XCTAssertEqual(ids(.automatic, WidgetArrangement()), ["zai", "cursor", "claude", "openai"], "Most urgent first until the user says otherwise")
        XCTAssertEqual(ids(.automatic, WidgetArrangement(hidden: ["cursor"])), ["zai", "claude", "openai"])
        let own = WidgetArrangement(order: .manual, sequence: ["openai", "claude", "cursor", "zai"], hidden: ["claude"])
        XCTAssertEqual(ids(.automatic, own), ["openai", "cursor", "zai"], "A reached limit doesn't move a row the user placed")
        XCTAssertEqual(ids(.claude, own), ["claude", "openai", "cursor", "zai"], "A widget set to one provider shows it, switched on or not")
        XCTAssertEqual(ids(.cursor, own), ["cursor", "openai", "zai"])

        let entry = ReadingsEntry.make(cache, choice: .automatic, arrangement: own, date: now)
        XCTAssertEqual(entry.limitReached(beyond: 2)?.id, "zai", "Out of sight in a Medium of two rows, so the widget names it")
        XCTAssertNil(entry.limitReached(beyond: 3))

        var old = reading("zai", used: 100)
        old.provider.checkedAt = now.addingTimeInterval(-2 * 3600)
        let aged = ReadingCache(savedAt: now, isSample: false, items: [old, reading("cursor", used: 90), reading("claude", used: 50), reading("openai", used: 20)])
        let stale = ReadingsEntry.make(aged, choice: .automatic, arrangement: own, date: now)
        XCTAssertEqual(stale.items.last?.id, "zai")
        XCTAssertEqual(stale.items.last?.provider.isLive, false)
        XCTAssertNil(stale.limitReached(beyond: 2), "A stale reading at its limit isn't announced as a limit reached")

        let none = ReadingsEntry.make(cache, choice: .automatic, arrangement: WidgetArrangement(hidden: ["zai", "cursor", "claude", "openai"]), date: now)
        XCTAssertTrue(none.items.isEmpty)
        XCTAssertTrue(none.allHidden)
        XCTAssertNil(none.unavailableProvider)
        XCTAssertFalse(ReadingsEntry.make(nil, choice: .automatic, arrangement: own, date: now).allHidden, "No readings isn't everything switched off")
    }

    @MainActor
    func testAccountChangePurgesRemoteCacheAndRetainsDeviceLocalReadings() throws {
        let defaults = makeDefaults()
        defaults.set([Provider.openrouter.rawValue], forKey: MobileStore.Keys.keyedProviders)
        let folder = try makeFolder()
        func item(_ provider: Provider, source: String) -> ReadingCache.Item {
            .init(provider: RelayProvider(id: provider.rawValue, name: provider.rawValue, shortName: provider.rawValue,
                monogram: "X", tint: "#000000", state: "live", checkedAt: .now, primaryWindowID: "weekly",
                windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: 42)]), source: source)
        }
        let url = folder.appendingPathComponent(ReadingCache.fileName)
        try ReadingCache(savedAt: .now, isSample: false,
            items: [item(.claude, source: "Mac"), item(.openrouter, source: MobileStore.localLabel)]).save(to: url)
        let store = makeStore(defaults: defaults, folder: folder)
        XCTAssertEqual(store.readings.count, 2)
        store.accountChanged()
        XCTAssertEqual(store.readings.map(\.id), [Provider.openrouter.rawValue])
        XCTAssertEqual(PhoneCacheAccess.load(at: url, defaults: defaults)?.items.map(\.id), [Provider.openrouter.rawValue])
        XCTAssertEqual(makeStore(defaults: defaults, folder: folder).readings.map(\.id), [Provider.openrouter.rawValue])
    }

    @MainActor
    func testFailedNotificationSchedulingRemainsRetryableAndIsNotClaimedAsShown() async throws {
        let defaults = makeDefaults()
        let calls = Mutex(0)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: MobileFixtureKeychain().keys, directory: try makeFolder(), connectOnIPhone: false,
            notificationScheduler: { _ in
                let attempt = calls.withLock { count in count += 1; return count }
                if attempt == 1 { throw NSError(domain: "mock.notification", code: 1) }
            }, platformEffects: .inert, launchDefaults: defaults)
        let alert = UsageAlert(id: "test-alert", provider: "openrouter", kind: .threshold, level: 80,
            title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
        let failed = await store.deliverAlerts([alert], now: now)
        XCTAssertTrue(failed.isEmpty, "The ledger must not mark a rejected notification as sent")
        XCTAssertNil(defaults.data(forKey: MobileStore.Keys.unclaimedAlerts), "No notification was shown to claim later")
        let retried = await store.deliverAlerts([alert], now: now.addingTimeInterval(60))
        XCTAssertEqual(retried, [alert.id])
        XCTAssertNotNil(defaults.data(forKey: MobileStore.Keys.unclaimedAlerts))
        XCTAssertEqual(calls.withLock { $0 }, 2)
    }

    func testWidgetsSeeTheAppsCallsThroughTheSharedGate() {
        let defaults = makeDefaults()
        KeyFetchGate(defaults: defaults, lockDirectory: nil).recordAttempt(.anthropicOrg, at: now)
        let widget = KeyFetchGate(defaults: defaults, lockDirectory: nil)
        XCTAssertTrue(widget.isResting(.anthropicOrg, now: now.addingTimeInterval(60)), "Anthropic's cost report allows a call every 15 minutes")
        XCTAssertFalse(widget.isResting(.anthropicOrg, now: now.addingTimeInterval(15 * 60)))

        widget.block(.openrouter, until: now.addingTimeInterval(600))
        XCTAssertTrue(KeyFetchGate(defaults: defaults, lockDirectory: nil).isResting(.openrouter, now: now), "A 429 in a widget holds the app off too")
        XCTAssertFalse(KeyFetchGate(defaults: makeDefaults(), lockDirectory: nil).isResting(.openrouter, now: now))
    }

    @MainActor
    func testResetCountdownTicksInItsLastHour() {
        XCTAssertEqual(ResetCountdown.text(resetsAt: now.addingTimeInterval(-60), date: now), Text("now"))
        XCTAssertEqual(ResetCountdown.text(resetsAt: now.addingTimeInterval(3 * 86_400 + 3600), date: now), Text(String("3d")))
        XCTAssertEqual(ResetCountdown.text(resetsAt: now.addingTimeInterval(2 * 86_400 + 3600), date: now), Text(String("2d 1h")))
        XCTAssertEqual(ResetCountdown.text(resetsAt: now.addingTimeInterval(2 * 3600 + 13 * 60), date: now), Text(String("2h")), "In words until the last hour")
        XCTAssertFalse(ResetCountdown.ticks(resetsAt: now.addingTimeInterval(3600), date: now))
        XCTAssertTrue(ResetCountdown.ticks(resetsAt: now.addingTimeInterval(3599), date: now))
        let ticking = ResetCountdown.text(resetsAt: now.addingTimeInterval(48 * 60), date: now)
        XCTAssertNotEqual(ticking, Text("now"))
        XCTAssertNotEqual(ticking, Text(String("1h")), "In the last hour the clock counts down by itself, without reloads")
    }

    @MainActor
    func testAcceptedNotificationSurvivesCancellationAndIsNotReplayedAfterRelaunch() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let alert = UsageAlert(id: "accepted-before-cancellation", provider: "openrouter", kind: .threshold,
            level: 80, title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
        var ledger = AlertLedger()
        ledger.pending = [.init(alert: alert, raisedAt: now)]
        ledger.save(to: folder)
        let calls = Mutex(0)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: MobileFixtureKeychain().keys, directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in
                calls.withLock { $0 += 1 }
                withUnsafeCurrentTask { $0?.cancel() }
            }, platformEffects: .inert, launchDefaults: defaults)
        let delivery = Task { @MainActor in await store.deliverAlerts([alert], now: now) }
        let accepted = await delivery.value
        XCTAssertTrue(delivery.isCancelled)
        XCTAssertEqual(accepted, [alert.id])
        let saved = AlertLedger.load(from: folder)
        XCTAssertEqual(saved.sent[alert.id], now)
        XCTAssertTrue(saved.pending.isEmpty)
        let shown = try XCTUnwrap(defaults.data(forKey: MobileStore.Keys.unclaimedAlerts))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: shown) as? [Any])?.count, 1,
                       "A successful offline schedule must still be claimed when iCloud returns")
        let ledgerURL = folder.appendingPathComponent(AlertLedger.fileName)
        let acknowledged = try Data(contentsOf: ledgerURL)

        let relaunched = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: MobileFixtureKeychain().keys, directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in calls.withLock { $0 += 1 } }, platformEffects: .inert, launchDefaults: defaults)
        let replay = await relaunched.deliverAlerts([alert], now: now.addingTimeInterval(60))
        XCTAssertTrue(replay.isEmpty, "Already persisted incoming alert IDs are skipped")
        XCTAssertEqual(calls.withLock { $0 }, 1)
        XCTAssertEqual(try Data(contentsOf: ledgerURL), acknowledged, "A retry must not rewrite an existing acknowledgement")
    }

    @MainActor
    func testCancellationAfterFirstScheduleLeavesSecondAlertPendingUntilNextPass() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        func alert(_ id: String) -> UsageAlert {
            .init(id: id, provider: "openrouter", kind: .threshold, level: 80,
                  title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
        }
        let first = alert("first-accepted")
        let second = alert("second-pending")
        var ledger = AlertLedger()
        ledger.pending = [first, second].map { .init(alert: $0, raisedAt: now) }
        ledger.save(to: folder)
        let calls = Mutex<[String]>([])
        let store = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: MobileFixtureKeychain().keys, directory: folder, connectOnIPhone: false,
            notificationScheduler: { request in
                let count = calls.withLock { calls in calls.append(request.identifier); return calls.count }
                if count == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }, platformEffects: .inert, launchDefaults: defaults)
        let delivery = Task { @MainActor in await store.deliverAlerts([first, second], now: now) }
        let accepted = await delivery.value
        XCTAssertEqual(accepted, [first.id])
        XCTAssertEqual(calls.withLock { $0 }, [first.id], "Cancellation prevents the second physical schedule")
        let interrupted = AlertLedger.load(from: folder)
        XCTAssertEqual(interrupted.sent[first.id], now)
        XCTAssertNil(interrupted.sent[second.id])
        XCTAssertEqual(interrupted.pending.map(\.alert.id), [second.id])

        let retried = await store.deliverAlerts([first, second], now: now.addingTimeInterval(60))
        XCTAssertEqual(retried, [second.id])
        XCTAssertEqual(calls.withLock { $0 }, [first.id, second.id])
        let completed = AlertLedger.load(from: folder)
        XCTAssertTrue(completed.pending.isEmpty)
        XCTAssertEqual(completed.sent[first.id], now)
        XCTAssertEqual(completed.sent[second.id], now.addingTimeInterval(60))
    }

    @MainActor
    private final class AccountChangingStore {
        weak var store: MobileStore?
    }

    private func mockNotificationKeys() -> APIKeyStore {
        MobileFixtureKeychain().keys
    }

    @MainActor
    func testAcceptedScheduleIsNotReplayedWhenTheAccountChangesDuringTheAwait() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let alert = UsageAlert(id: "accepted-before-account-change", provider: "openrouter", kind: .threshold,
            level: 80, title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
        var ledger = AlertLedger()
        ledger.pending = [.init(alert: alert, raisedAt: now)]
        ledger.save(to: folder)
        let changing = AccountChangingStore()
        let calls = Mutex(0)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: mockNotificationKeys(), directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in
                let count = calls.withLock { calls in calls += 1; return calls }
                await Task.yield()
                if count == 1 { changing.store?.accountChanged() }
            }, platformEffects: .inert, launchDefaults: defaults)
        changing.store = store
        let accepted = await store.deliverAlerts([alert], now: now)
        XCTAssertEqual(accepted, [alert.id])
        let saved = AlertLedger.load(from: folder)
        XCTAssertEqual(saved.sent[alert.id], now)
        XCTAssertTrue(saved.pending.isEmpty)
        let shown = defaults.data(forKey: MobileStore.Keys.unclaimedAlerts)
        XCTAssertNotNil(shown, "The physically scheduled alert remains claimable in the new account")
        if let shown {
            XCTAssertEqual((try JSONSerialization.jsonObject(with: shown) as? [Any])?.count, 1)
        }
        let generation = try XCTUnwrap(PhoneCacheAccess.generation(in: defaults))
        XCTAssertEqual(PhoneCacheAccess.load(at: folder.appendingPathComponent(ReadingCache.fileName), defaults: defaults)?.accountGeneration,
                       generation, "Acknowledgement must not restore the previous account's cache marker")

        let nextPass = await store.deliverAlerts([alert], now: now.addingTimeInterval(60))
        XCTAssertTrue(nextPass.isEmpty)
        let relaunched = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: mockNotificationKeys(), directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in calls.withLock { $0 += 1 } }, platformEffects: .inert, launchDefaults: defaults)
        let replay = await relaunched.deliverAlerts([alert], now: now.addingTimeInterval(120))
        XCTAssertTrue(replay.isEmpty)
        XCTAssertEqual(calls.withLock { $0 }, 1, "One accepted physical schedule remains one schedule across retries and relaunch")
    }

    @MainActor
    func testAccountChangeAfterAcceptedOwnClaimKeepsSecondAlertPending() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        func alert(_ id: String) -> UsageAlert {
            .init(id: id, provider: "openrouter", kind: .threshold, level: 80,
                  title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
        }
        let first = alert("own-claim-accepted")
        let second = alert("own-claim-not-scheduled")
        var ledger = AlertLedger()
        ledger.pending = [first, second].map { .init(alert: $0, raisedAt: now) }
        ledger.save(to: folder)
        let changing = AccountChangingStore()
        let calls = Mutex<[String]>([])
        let store = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: mockNotificationKeys(), directory: folder, connectOnIPhone: false,
            notificationScheduler: { request in
                let count = calls.withLock { calls in calls.append(request.identifier); return calls.count }
                if count == 1 { changing.store?.accountChanged() }
            }, claimAlert: { _, _ in .ours }, platformEffects: .inert, launchDefaults: defaults)
        changing.store = store
        let accepted = await store.deliverAlerts([first, second], now: now)
        XCTAssertEqual(accepted, [first.id])
        XCTAssertEqual(calls.withLock { $0 }, [first.id], "No second schedule can start under a superseded account")
        let interrupted = AlertLedger.load(from: folder)
        XCTAssertEqual(interrupted.sent[first.id], now)
        XCTAssertNil(interrupted.sent[second.id])
        XCTAssertEqual(interrupted.pending.map(\.alert.id), [second.id])
        XCTAssertNotNil(defaults.data(forKey: MobileStore.Keys.unclaimedAlerts),
                        "The old account's claim cannot stand for a notification accepted after the switch")

        let retried = await store.deliverAlerts([first, second], now: now.addingTimeInterval(60))
        XCTAssertEqual(retried, [second.id])
        XCTAssertEqual(calls.withLock { $0 }, [first.id, second.id])
        XCTAssertTrue(AlertLedger.load(from: folder).pending.isEmpty)
    }

    @MainActor
    func testAccountChangeDuringClaimAwaitAcknowledgesTakenAndSchedulesOwnClaim() async throws {
        for result in [MobileStore.Claim.taken, .ours] {
            let defaults = makeDefaults()
            let folder = try makeFolder()
            let first = UsageAlert(id: "claim-in-flight", provider: "openrouter", kind: .threshold,
                level: 80, title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
            let second = UsageAlert(id: "claim-not-started", provider: "openrouter", kind: .threshold,
                level: 80, title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
            var ledger = AlertLedger()
            ledger.pending = [first, second].map { .init(alert: $0, raisedAt: now) }
            ledger.save(to: folder)
            let changing = AccountChangingStore()
            let calls = Mutex(0)
            let store = MobileStore(defaults: defaults, containerIdentifier: nil,
                keys: mockNotificationKeys(), directory: folder, connectOnIPhone: false,
                notificationScheduler: { _ in calls.withLock { $0 += 1 } }, claimAlert: { _, _ in
                    await Task.yield()
                    changing.store?.accountChanged()
                    return result
                }, platformEffects: .inert, launchDefaults: defaults)
            changing.store = store
            let accepted = await store.deliverAlerts([first, second], now: now)
            XCTAssertEqual(accepted, [first.id], "Finish the current device-local alert and stop later alerts")
            let saved = AlertLedger.load(from: folder)
            XCTAssertEqual(saved.sent[first.id], now)
            XCTAssertNil(saved.sent[second.id])
            XCTAssertEqual(saved.pending.map(\.alert.id), [second.id])
            switch result {
            case .taken:
                XCTAssertEqual(calls.withLock { $0 }, 0, "A confirmed prior delivery must never be scheduled locally")
                XCTAssertNil(defaults.data(forKey: MobileStore.Keys.unclaimedAlerts))
            case .ours:
                XCTAssertEqual(calls.withLock { $0 }, 1, "An own claim needs accepted physical scheduling before acknowledgement")
                XCTAssertNotNil(defaults.data(forKey: MobileStore.Keys.unclaimedAlerts),
                                "The old account's claim cannot stand for the new account's local notification")
            case .unasked:
                XCTFail("This control uses only confirmed claim outcomes")
            }
        }
    }

    @MainActor
    func testFailedScheduleAcrossAccountChangeStaysPendingAndRetryable() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let alert = UsageAlert(id: "rejected-after-account-change", provider: "openrouter", kind: .threshold,
            level: 80, title: "Usage", body: "Limit", resetsAt: nil, isUrgent: false)
        var ledger = AlertLedger()
        ledger.pending = [.init(alert: alert, raisedAt: now)]
        ledger.save(to: folder)
        let changing = AccountChangingStore()
        let calls = Mutex(0)
        let store = MobileStore(defaults: defaults, containerIdentifier: nil,
            keys: mockNotificationKeys(), directory: folder, connectOnIPhone: false,
            notificationScheduler: { _ in
                let count = calls.withLock { calls in calls += 1; return calls }
                if count == 1 {
                    changing.store?.accountChanged()
                    throw NSError(domain: "mock.notification", code: 1)
                }
            }, platformEffects: .inert, launchDefaults: defaults)
        changing.store = store
        let failed = await store.deliverAlerts([alert], now: now)
        XCTAssertTrue(failed.isEmpty)
        let saved = AlertLedger.load(from: folder)
        XCTAssertNil(saved.sent[alert.id])
        XCTAssertEqual(saved.pending.map(\.alert.id), [alert.id])
        XCTAssertNil(defaults.data(forKey: MobileStore.Keys.unclaimedAlerts))
        let retried = await store.deliverAlerts([alert], now: now.addingTimeInterval(60))
        XCTAssertEqual(retried, [alert.id])
        XCTAssertEqual(calls.withLock { $0 }, 2)
    }
}

private final class LiveClock: Sendable {
    private let state: Mutex<Date>
    let end: Date

    init(_ start: Date, runs seconds: TimeInterval) {
        state = Mutex(start)
        end = start.addingTimeInterval(seconds)
    }

    var now: Date { state.withLock { $0 } }

    func sleep(_ seconds: TimeInterval) async throws {
        let next = state.withLock { $0 = $0.addingTimeInterval(seconds); return $0 }
        if next > end { throw CancellationError() }
        await Task.yield()
    }
}

extension MobileStoreTests {
    private func liveMac(checked: Date, used: Double = 40, live: RelayLive?) -> CloudRelay.Contents {
        var contents = cloudContents(checked: checked)
        contents.sources[0].envelope?.providers[0].windows[0].used = used
        contents.sources[0].envelope?.live = live
        return contents
    }

    @MainActor
    private func liveStore(defaults: UserDefaults, folder: URL, reads: MobileRelayReads) -> MobileStore {
        var effects = MobilePlatformEffects.inert
        effects.applicationIsBackground = { true }
        return MobileStore(defaults: defaults, containerIdentifier: nil, keys: MobileFixtureKeychain().keys,
            directory: folder, connectOnIPhone: false, platformEffects: effects, launchDefaults: defaults,
            sessions: nil, relayReads: reads)
    }

    @MainActor
    func testAskingTheMacWaitsOutICloudsRetryAfterBeforeWritingOrReadingAgain() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let clock = LiveClock(now, runs: 60)
        let writes = Mutex<[Date]>([])
        let reads = Mutex<[Date]>([])
        let contents = liveMac(checked: now, live: RelayLive())
        let store = liveStore(defaults: defaults, folder: folder, reads: MobileRelayReads(
            accountStatus: { .available }, contents: { contents },
            sources: { _ in
                reads.withLock { $0.append(clock.now) }
                return CloudRelay.SourceRead(sources: contents.sources, missing: [])
            },
            requestLive: { _, _, _ in
                let first = writes.withLock { $0.append(clock.now); return $0.count == 1 }
                if first { throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 30.0]) }
            }))
        await store.refresh(force: true, now: now)
        await store.watchLive(clock: { clock.now }, sleep: { try await clock.sleep($0) })
        let written = writes.withLock { $0 }
        XCTAssertEqual(written.first, now)
        XCTAssertGreaterThanOrEqual(written.dropFirst().first ?? .distantPast, now.addingTimeInterval(30), "The ask waits out iCloud's 30 seconds")
        XCTAssertTrue(reads.withLock { $0 }.allSatisfy { $0 >= now.addingTimeInterval(30) }, "So do the reads")
    }

    @MainActor
    func testAMacThatAnsweredOnceAndWentQuietIsNoLongerCalledLive() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let clock = LiveClock(now, runs: 240)
        let asked = Mutex<(viewer: String, at: Date)?>(nil)
        let states = Mutex<[(TimeInterval, MobileStore.LiveState)]>([])
        let base = liveMac(checked: now.addingTimeInterval(-300), live: RelayLive())
        let start = now
        let store = liveStore(defaults: defaults, folder: folder, reads: MobileRelayReads(
            accountStatus: { .available }, contents: { base },
            sources: { _ in
                guard let ask = asked.withLock({ $0 }) else { return CloudRelay.SourceRead(sources: base.sources, missing: []) }
                var answered = base
                answered.sources[0].envelope?.checkedAt = ask.at.addingTimeInterval(5)
                answered.sources[0].envelope?.live = RelayLive(served: [ask.viewer: ask.at], until: ask.at.addingTimeInterval(150))
                return CloudRelay.SourceRead(sources: answered.sources, missing: [])
            },
            requestLive: { viewer, requestedAt, _ in asked.withLock { $0 = $0 ?? (viewer, requestedAt) } }))
        await store.refresh(force: true, now: now)
        await store.watchLive(clock: { clock.now }, sleep: { seconds in
            let state = await MainActor.run { store.liveState }
            states.withLock { $0.append((clock.now.timeIntervalSince(start), state)) }
            try await clock.sleep(seconds)
        })
        let seen = states.withLock { $0 }
        XCTAssertTrue(seen.contains { $0.0 < 150 && $0.1 == .live }, "Answered: live")
        XCTAssertFalse(seen.filter { $0.0 > 160 }.isEmpty)
        XCTAssertTrue(seen.filter { $0.0 > 160 }.allSatisfy { $0.1 == .unanswered }, "Past the Mac's last until, it isn't live any more")
    }

    @MainActor
    func testAnEarlierFullReadCannotTakeBackANewerNumberReadLive() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let hold = Mutex(false)
        let old = liveMac(checked: now, used: 40, live: RelayLive())
        let newer = liveMac(checked: now.addingTimeInterval(20), used: 64, live: RelayLive())
        let store = liveStore(defaults: defaults, folder: folder, reads: MobileRelayReads(
            accountStatus: { .available },
            contents: {
                while hold.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(20)) }
                return old
            },
            sources: { _ in CloudRelay.SourceRead(sources: newer.sources, missing: []) },
            requestLive: { _, _, _ in }))
        await store.refresh(force: true, now: now)
        hold.withLock { $0 = true }
        let slow = Task { await store.refresh(force: true, includeKeys: false, now: now.addingTimeInterval(1)) }
        try await Task.sleep(for: .milliseconds(100))
        let clock = LiveClock(now.addingTimeInterval(21), runs: 1)
        await store.watchLive(clock: { clock.now }, sleep: { try await clock.sleep($0) })
        XCTAssertEqual(store.readings.first?.provider.windows.first?.used, 64, "The live read shows the newer number")
        hold.withLock { $0 = false }
        await slow.value
        XCTAssertEqual(store.readings.first?.provider.windows.first?.used, 64, "and the full read that began earlier doesn't take it back")
    }
}

extension MobileStoreTests {
    @MainActor
    func testAPushWhileLiveReadsOnlyTheMacsAndShowsTheirNewNumber() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let fullReads = Mutex(0)
        let second = Date().timeIntervalSinceReferenceDate.rounded(.down) - 30
        let start = Date(timeIntervalSinceReferenceDate: second.nextUp.nextUp.nextUp)
        let latest = Mutex(liveMac(checked: start, used: 40, live: RelayLive()))
        let store = liveStore(defaults: defaults, folder: folder, reads: MobileRelayReads(
            accountStatus: { .available },
            contents: { fullReads.withLock { $0 += 1 }; return latest.withLock { $0 } },
            sources: { _ in CloudRelay.SourceRead(sources: latest.withLock { $0 }.sources, missing: []) },
            requestLive: { _, _, _ in }))
        await store.refresh(force: true, now: start)
        let live = Task { await store.watchLive(sleep: { _ in try await Task.sleep(for: .seconds(3600)) }) }
        while store.liveState == .off { try await Task.sleep(for: .milliseconds(10)) }
        let before = fullReads.withLock { $0 }
        let newer = liveMac(checked: Date().addingTimeInterval(-1), used: 71, live: RelayLive())
        latest.withLock { $0 = newer }
        let changed = await store.refreshForPush()
        live.cancel()
        await live.value
        XCTAssertTrue(changed)
        XCTAssertEqual(store.readings.first?.provider.windows.first?.used, 71, "The Mac's send reaches the screen on its push")
        XCTAssertEqual(fullReads.withLock { $0 }, before, "without a whole refresh behind it")
    }

    @MainActor
    func testNormalReadRelayDoesNotSpeculativelyCallSourcesByName() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let contents = cloudContents(checked: now)
        let sourceCalls = Mutex(0)
        let store = liveStore(defaults: defaults, folder: folder, reads: MobileRelayReads(
            accountStatus: { .available },
            contents: { contents },
            sources: { _ in
                sourceCalls.withLock { $0 += 1 }
                return CloudRelay.SourceRead(sources: contents.sources, missing: [])
            }
        ))
        await store.refresh(force: true, includeKeys: false, now: now)
        await store.refresh(force: true, includeKeys: false, now: now.addingTimeInterval(120))
        XCTAssertEqual(sourceCalls.withLock { $0 }, 0, "Normal refreshes must not speculatively race sources(named:) against contents(known:)")
    }

    @MainActor
    func testKeepCurrentSkipsFullCloudReadWhileLiveAndWatchLiveUsesConditionalSources() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let fullReads = Mutex(0)
        let liveSourceCalls = Mutex(0)
        let fallbackSourceCalls = Mutex(0)
        let asked = Mutex<(viewer: String, at: Date)?>(nil)
        let base = liveMac(checked: now, used: 40, live: RelayLive())
        let store = liveStore(defaults: defaults, folder: folder, reads: MobileRelayReads(
            accountStatus: { .available },
            contents: {
                fullReads.withLock { $0 += 1 }
                return base
            },
            sources: { _ in
                fallbackSourceCalls.withLock { $0 += 1 }
                return CloudRelay.SourceRead(sources: base.sources, missing: [])
            },
            liveSources: { _ in
                liveSourceCalls.withLock { $0 += 1 }
                var answered = base
                if let ask = asked.withLock({ $0 }) {
                    answered.sources[0].envelope?.checkedAt = ask.at.addingTimeInterval(1)
                    answered.sources[0].envelope?.live = RelayLive(served: [ask.viewer: ask.at], until: ask.at.addingTimeInterval(150))
                }
                return CloudRelay.SourceRead(sources: answered.sources, missing: [])
            },
            requestLive: { viewer, requestedAt, _ in asked.withLock { $0 = (viewer, requestedAt) } }
        ))
        await store.refresh(force: true, now: now)
        let readsBeforeLive = fullReads.withLock { $0 }
        let live = Task { await store.watchLive(sleep: { _ in try await Task.sleep(for: .seconds(3600)) }) }
        while store.liveState != .live { try await Task.sleep(for: .milliseconds(10)) }

        let ticks = Mutex(0)
        await store.keepCurrent(interval: 120) { _ in
            let count = ticks.withLock { $0 += 1; return $0 }
            if count == 2 { throw CancellationError() }
        }
        live.cancel()
        await live.value

        XCTAssertGreaterThan(liveSourceCalls.withLock { $0 }, 0, "watchLive must use conditional liveSources")
        XCTAssertEqual(fallbackSourceCalls.withLock { $0 }, 0, "watchLive should not use unconditional sources when liveSources is set")
        XCTAssertEqual(fullReads.withLock { $0 }, readsBeforeLive, "keepCurrent must skip redundant full cloud reads while live")
    }

    @MainActor
    func testSilentPushSkipsHistoryAndPreferencesWhileKeepingCachedHistoryIntact() async throws {
        let defaults = makeDefaults()
        let folder = try makeFolder()
        let fullReads = Mutex(0)
        let pushReads = Mutex(0)
        var week = UsageHistory(endingAt: now)
        _ = week.record(40, at: now)
        let history = RelayHistory(series: [RelayHistory.key(provider: "claude", window: "weekly"): week])
        var initial = cloudContents(checked: now)
        initial.histories = ["mac-fixture": history]
        var remotePrefs = AlertPreferences()
        remotePrefs.lowBalance = false
        remotePrefs.touch(now: now)
        initial.alertPreferences = remotePrefs

        var updated = cloudContents(checked: now.addingTimeInterval(30))
        updated.sources[0].envelope?.providers[0].windows[0].used = 63
        updated.histories = [:]
        updated.alertPreferences = nil

        let initialSnapshot = initial
        let updatedSnapshot = updated
        let store = liveStore(defaults: defaults, folder: folder, reads: MobileRelayReads(
            accountStatus: { .available },
            contents: {
                fullReads.withLock { $0 += 1 }
                return initialSnapshot
            },
            pushContents: {
                pushReads.withLock { $0 += 1 }
                return updatedSnapshot
            }
        ))

        await store.refresh(force: true, includeKeys: false, now: now)
        XCTAssertEqual(store.relayHistories["mac-fixture"], history)
        XCTAssertFalse(store.alertPreferences.lowBalance)

        let pushTime = now.addingTimeInterval(30)
        let changed = await store.refreshForPush(now: pushTime)
        XCTAssertTrue(changed)
        XCTAssertEqual(fullReads.withLock { $0 }, 1)
        XCTAssertEqual(pushReads.withLock { $0 }, 1, "Silent push must use lightweight pushContents")
        XCTAssertEqual(store.reading(id: "claude")?.provider.windows.first?.used, 63)
        XCTAssertEqual(store.relayHistories["mac-fixture"], history, "Cached history must stay intact on push read")
        XCTAssertFalse(store.alertPreferences.lowBalance, "Cached alert preferences must survive an omitted record on push read")
        let savedAfterPush = try XCTUnwrap(ReadingCache.load(from: folder.appendingPathComponent(ReadingCache.fileName)))
        XCTAssertEqual(savedAfterPush.cloudReadAt, pushTime)
        XCTAssertEqual(savedAfterPush.historyReadAt, now)
        let afterHistoryExpiry = now.addingTimeInterval(WidgetRefresher.maxAge + 10)
        XCTAssertFalse(savedAfterPush.needsWidgetRefresh(at: afterHistoryExpiry, maxAge: WidgetRefresher.maxAge, includeHistory: false))
        XCTAssertTrue(savedAfterPush.needsWidgetRefresh(at: afterHistoryExpiry, maxAge: WidgetRefresher.maxAge, includeHistory: true))

        var newerPrefs = remotePrefs
        newerPrefs.lowBalance = true
        newerPrefs.touch(now: pushTime.addingTimeInterval(30))
        var updatedWithPrefs = cloudContents(checked: pushTime.addingTimeInterval(30))
        updatedWithPrefs.sources[0].envelope?.providers[0].windows[0].used = 71
        updatedWithPrefs.histories = [:]
        updatedWithPrefs.alertPreferences = newerPrefs
        let thirdSnapshot = updatedWithPrefs
        let storeWithPrefs = liveStore(defaults: makeDefaults(), folder: try makeFolder(), reads: MobileRelayReads(
            accountStatus: { .available },
            contents: { initialSnapshot },
            pushContents: { thirdSnapshot }
        ))
        await storeWithPrefs.refresh(force: true, includeKeys: false, now: now)
        XCTAssertFalse(storeWithPrefs.alertPreferences.lowBalance)
        let changedWithPrefs = await storeWithPrefs.refreshForPush(now: pushTime.addingTimeInterval(30))
        XCTAssertTrue(changedWithPrefs)
        XCTAssertEqual(storeWithPrefs.reading(id: "claude")?.provider.windows.first?.used, 71)
        XCTAssertTrue(storeWithPrefs.alertPreferences.lowBalance, "Newer alert preferences arriving in pushContents must be adopted")
        XCTAssertEqual(storeWithPrefs.relayHistories["mac-fixture"], history)
    }
}

private final class EffectCalls: Sendable {
    private let calls = Mutex<[String]>([])
    func append(_ call: String) { calls.withLock { $0.append(call) } }
    var all: [String] { calls.withLock { $0 } }
}
