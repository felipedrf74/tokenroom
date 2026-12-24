import CloudKit
import Synchronization
import XCTest
@testable import Tokenroom

@MainActor
final class IdleWorkTests: XCTestCase {
    private func makeDefaults(enabled: [Provider] = []) -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: Int.random(in: 0..<1_000_000))
        addTeardownBlock { TestDefaults.remove(name) }
        defaults.set(enabled.map(\.rawValue), forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue), forKey: "knownProviders")
        return defaults
    }

    private func makeFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private final class Looks: Sendable {
        let waits = Mutex<[TimeInterval]>([])
        let poll = SteppedPoll()

        var count: Int { waits.withLock { $0.count } }

        func wait(_ seconds: TimeInterval) async throws {
            waits.withLock { $0.append(seconds) }
            try await poll.wait(seconds)
        }
    }

    private func store(_ relay: RelayPublisher, _ looks: Looks) -> QuotaStore {
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults()), clients: [], cache: SnapshotCache(directory: makeFolder()), relay: relay)
        store.waitForDemandPoll = { try await looks.wait($0) }
        store.startDemandWatch()
        return store
    }

    func testAMacWithSyncOffNeverWakesToLookForAnIPhoneAndLooksSoonAfterItIsTurnedOn() async throws {
        let cloud = DemandCloud()
        let relay = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        relay.isEnabled = false
        let looks = Looks()
        let store = store(relay, looks)
        defer { store.stop() }
        for _ in 0..<20 {
            looks.poll.step()
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(looks.count, 0, "Nothing can be read, so nothing may wake the Mac")
        XCTAssertEqual(cloud.reads, 0)

        relay.isEnabled = true
        await waitUntil { cloud.reads > 0 }
        XCTAssertEqual(looks.waits.withLock { $0.first }, LiveResponder.restingRetry)
        XCTAssertGreaterThan(cloud.reads, 0)
    }

    func testTheLookForAnIPhoneStopsWhenSyncIsTurnedOffAndNeverComesBackAfterStop() async throws {
        let cloud = DemandCloud()
        let relay = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let looks = Looks()
        let store = store(relay, looks)
        await waitUntil { looks.count == 1 }
        relay.isEnabled = false
        looks.poll.step()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(looks.count, 1)
        store.stop()
        relay.isEnabled = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(looks.count, 1)
        XCTAssertEqual(cloud.reads, 0)
    }

    func testAMacSignedOutOfICloudStopsLookingUntilAReadingGoesOut() async throws {
        let cloud = DemandCloud()
        cloud.publishFailure = CKError(.notAuthenticated)
        let relay = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let looks = Looks()
        let store = store(relay, looks)
        defer { store.stop() }
        await waitUntil { looks.count == 1 }
        await relay.publish(store.relayEnvelope(at: .now))
        XCTAssertEqual(relay.state, .noAccount)
        looks.poll.step()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(looks.count, 1)

        cloud.publishFailure = nil
        await relay.publish(store.relayEnvelope(at: .now))
        await waitUntil { looks.count == 2 }
        XCTAssertEqual(looks.waits.withLock { $0.last }, LiveResponder.restingRetry)
    }

    private final class ResumedSession: ProviderClient, @unchecked Sendable {
        let provider = Provider.claude
        private let lock = NSLock()
        private var reading: QuotaSnapshot
        private var reads = 0
        private var failure: ProviderError?

        init(_ reading: QuotaSnapshot) { self.reading = reading }

        func fail(_ error: ProviderError) { lock.withLock { failure = error } }

        var count: Int { lock.withLock { reads } }
        func write(_ next: QuotaSnapshot) { lock.withLock { reading = next } }
        func fetch() async -> Result<QuotaSnapshot, ProviderError> { lock.withLock { failure.map { .failure($0) } ?? .success(reading) } }
        func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot? {
            lock.withLock {
                reads += 1
                return reading
            }
        }
    }

    private func reading(_ used: Double, at date: Date) -> QuotaSnapshot {
        let reset = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 3600).rounded(.down) * 3600 + 5 * 86_400)
        return QuotaSnapshot(provider: .claude, usedPercent: used, resetsAt: reset, fetchedAt: date, primaryTitle: "Weekly",
                             windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: reset, observedAt: date)])
    }

    private func revisions(_ folder: URL) -> [String: Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Dictionary(uniqueKeysWithValues: names.map { name in
            let facts = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return (name, (facts?[.systemFileNumber] as? Int) ?? 0)
        })
    }

    private func codingStore(_ client: ResumedSession, folder: URL, cloud: StandInCloud? = nil) -> QuotaStore {
        codingStore(client, folder: folder, relay: cloud.map { RelayPublisher(defaults: makeDefaults(), cloud: $0) })
    }

    private func codingStore(_ client: ResumedSession, folder: URL, relay: RelayPublisher?) -> QuotaStore {
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.claude])), clients: [client],
                               cache: SnapshotCache(directory: folder), relay: relay)
        store.activitySleep = { _ in }
        store.waitBeforeSharing = { _ in try await Task.sleep(for: .seconds(3600)) }
        return store
    }

    private func answer(_ client: ResumedSession, _ store: QuotaStore, _ used: Double, at date: Date) async {
        client.write(reading(used, at: date))
        store.noteActivity([.claude])
        await waitUntil { store.checkedAt[.claude] == date }
        XCTAssertEqual(store.checkedAt[.claude], date)
    }

    func testRepeatedAnswersWithTheSameUsageWriteNoFilesAndNeverLookLikeARefresh() async throws {
        let start = Date().addingTimeInterval(-600)
        let client = ResumedSession(reading(40, at: start))
        let folder = makeFolder()
        let store = codingStore(client, folder: folder)
        await store.refresh(force: true)
        await answer(client, store, 40, at: start.addingTimeInterval(1))
        let before = revisions(folder)
        let refreshes = Mutex(0)
        withObservationTracking { _ = store.isRefreshing } onChange: { refreshes.withLock { $0 += 1 } }
        for step in 2..<62 { await answer(client, store, 40, at: start.addingTimeInterval(Double(step))) }
        XCTAssertEqual(revisions(folder), before, "Only the time moved, sixty times")
        XCTAssertEqual(refreshes.withLock { $0 }, 0)
        XCTAssertEqual(store.statuses[.claude]?.snapshot?.windows.first?.observedAt, start.addingTimeInterval(61), "The popover still shows the newest time")

        store.stop()
        let saved = SnapshotCache(directory: folder)
        XCTAssertEqual(saved.loadChecked()[.claude], start.addingTimeInterval(61), "Quitting writes what was only in memory")
        XCTAssertEqual(saved.load()[.claude]?.windows.first?.observedAt, start.addingTimeInterval(61))
    }

    func testWakingAgesTheReadingsAtOnce() async throws {
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults()), clients: [], cache: SnapshotCache(directory: makeFolder()))
        let waits = Mutex(0)
        store.waitToAge = { _ in
            waits.withLock { $0 += 1 }
            try await Task.sleep(for: .seconds(3600))
        }
        store.start()
        defer { store.stop() }
        await waitUntil { waits.withLock { $0 } > 0 && !store.isRefreshing }
        let asleep = Date().addingTimeInterval(-7200)
        store.ageReadings(at: asleep)
        store.didWake()
        await waitUntil { store.presentationNow > asleep }
        XCTAssertLessThan(abs(store.presentationNow.timeIntervalSinceNow), 60, "Time asleep counts the moment the Mac wakes")
    }

    func testWakingShortensTheWaitOfADeferredSendByTheTimeAsleep() async throws {
        let start = Date().addingTimeInterval(-600)
        let client = ResumedSession(reading(40, at: start))
        let store = codingStore(client, folder: makeFolder(), cloud: StandInCloud())
        let slept = Mutex<TimeInterval>(0)
        let waits = Mutex<[TimeInterval]>([])
        store.sharingClock = { Date().addingTimeInterval(slept.withLock { $0 }) }
        store.waitBeforeSharing = { seconds in
            waits.withLock { $0.append(seconds) }
            try await Task.sleep(for: .seconds(3600))
        }
        defer { store.stop() }
        await store.refresh(force: true)
        await answer(client, store, 57, at: start.addingTimeInterval(5))
        await waitUntil { waits.withLock { !$0.isEmpty } }
        let planned = try XCTUnwrap(waits.withLock { $0.last })
        let armed = waits.withLock { $0.count }
        XCTAssertGreaterThan(planned, 30)

        slept.withLock { $0 = planned / 2 }
        store.didWake()
        await waitUntil { waits.withLock { $0.count } > armed }
        let left = try XCTUnwrap(waits.withLock { $0.dropFirst(armed).first })
        XCTAssertEqual(left, planned / 2, accuracy: 5)
    }

    func testSleepWritesWhatWasOnlyInMemory() async throws {
        let start = Date().addingTimeInterval(-600)
        let client = ResumedSession(reading(40, at: start))
        let folder = makeFolder()
        let store = codingStore(client, folder: folder)
        defer { store.stop() }
        await store.refresh(force: true)
        await answer(client, store, 40, at: start.addingTimeInterval(9))
        store.willSleep()
        XCTAssertEqual(SnapshotCache(directory: folder).loadChecked()[.claude], start.addingTimeInterval(9))
    }

    func testAnAnswerThatChangesTheUsageIsSavedAndSharedAtOnce() async throws {
        let start = Date().addingTimeInterval(-600)
        let client = ResumedSession(reading(40, at: start))
        let folder = makeFolder()
        let cloud = StandInCloud()
        let store = codingStore(client, folder: folder, cloud: cloud)
        defer { store.stop() }
        let clock = Mutex(Date())
        store.sharingClock = { clock.withLock { $0 } }
        await store.refresh(force: true)
        clock.withLock { $0 += RelayPublishPolicy.minimumInterval + 1 }
        await answer(client, store, 57, at: start.addingTimeInterval(5))
        await waitUntil { cloud.envelopes.last?.providers.first?.windows.first?.used == 57 }
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.windows.first?.used, 57)
        XCTAssertEqual(SnapshotCache(directory: folder).load()[.claude]?.usedPercent, 57)
    }

    func testAProviderThatRecoversWithTheSameUsageIsSavedAndSharedAtOnce() async throws {
        let start = Date().addingTimeInterval(-ReadingFreshness.staleAfter - 600)
        let client = ResumedSession(reading(40, at: start))
        let folder = makeFolder()
        let cloud = StandInCloud()
        let store = codingStore(client, folder: folder, cloud: cloud)
        defer { store.stop() }
        let clock = Mutex(Date())
        store.sharingClock = { clock.withLock { $0 } }
        await store.refresh(force: true)
        clock.withLock { $0 += RelayPublishPolicy.statusInterval + 1 }
        client.fail(.rateLimited(until: Date().addingTimeInterval(1800)))
        await store.credentialsChanged(for: .claude)
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.state, "rateLimited")
        clock.withLock { $0 += RelayPublishPolicy.statusInterval + 1 }

        let recovered = Date()
        await answer(client, store, 40, at: recovered)
        guard case .live = store.statuses[.claude] else { return XCTFail("\(String(describing: store.statuses[.claude]))") }
        await waitUntil { cloud.envelopes.last?.providers.first?.state == "live" }
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.state, "live", "The iPhone hears that it is back")
        let saved = try XCTUnwrap(SnapshotCache(directory: folder).loadChecked()[.claude])
        XCTAssertEqual(saved.timeIntervalSince(recovered), 0, accuracy: 0.01)
    }

    func testAnOldReadingThatIsConfirmedIsSavedAtOnce() async throws {
        let old = Date().addingTimeInterval(-ReadingFreshness.staleAfter - 600)
        let client = ResumedSession(reading(40, at: old))
        let folder = makeFolder()
        let store = codingStore(client, folder: folder)
        defer { store.stop() }
        await store.refresh(force: true)
        XCTAssertTrue(store.presentationStatus(for: .claude, at: .now).isStale)
        let now = Date()
        await answer(client, store, 40, at: now)
        let saved = try XCTUnwrap(SnapshotCache(directory: folder).loadChecked()[.claude])
        XCTAssertEqual(saved.timeIntervalSince(now), 0, accuracy: 0.01, "It went from old to current, which shows")
    }

    func testAReadingOnlyInMemoryIsWrittenWithinMinutesWithICloudOff() async throws {
        let start = Date().addingTimeInterval(-600)
        let client = ResumedSession(reading(40, at: start))
        let folder = makeFolder()
        let store = codingStore(client, folder: folder)
        defer { store.stop() }
        await store.refresh(force: true)
        await answer(client, store, 40, at: start.addingTimeInterval(9))
        store.ageReadings(at: .now.addingTimeInterval(60))
        XCTAssertEqual(SnapshotCache(directory: folder).loadChecked()[.claude], start, "Not on every tick of the popover's clock")
        store.ageReadings(at: .now.addingTimeInterval(301))
        XCTAssertEqual(SnapshotCache(directory: folder).loadChecked()[.claude], start.addingTimeInterval(9))
        let written = revisions(folder)
        store.ageReadings(at: .now.addingTimeInterval(1200))
        XCTAssertEqual(revisions(folder), written, "Nothing new, nothing written")
    }

    private func partial(_ used: Double, fetchedAt: Date, observedAt: Date?) -> QuotaSnapshot {
        let reset = Date(timeIntervalSince1970: (fetchedAt.timeIntervalSince1970 / 3600).rounded(.down) * 3600 + 5 * 86_400)
        return QuotaSnapshot(provider: .claude, usedPercent: used, resetsAt: reset, fetchedAt: fetchedAt, primaryTitle: "Weekly", windows: [
            QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: reset, observedAt: observedAt),
            QuotaWindow(id: "opus", kind: .weekly, title: "Opus weekly", usedPercent: 10, resetsAt: reset),
        ])
    }

    func testRepeatedTurnsThatCoverOneWindowOfAnOldReadingWriteOnlyTheFirstTime() async throws {
        let old = Date().addingTimeInterval(-ReadingFreshness.staleAfter - 600), start = Date().addingTimeInterval(-60)
        let client = ResumedSession(partial(40, fetchedAt: old, observedAt: nil))
        let folder = makeFolder()
        let store = codingStore(client, folder: folder)
        defer { store.stop() }
        await store.refresh(force: true)
        func observed() -> Date? { store.statuses[.claude]?.snapshot?.windows.first?.observedAt }
        func turn(_ step: Double) async {
            client.write(partial(40, fetchedAt: old, observedAt: start.addingTimeInterval(step)))
            store.noteActivity([.claude])
            await waitUntil { observed() == start.addingTimeInterval(step) }
            for _ in 0..<20 { await Task.yield() }
        }
        let first = revisions(folder)
        await turn(1)
        await waitUntil { revisions(folder) != first }
        XCTAssertNotEqual(revisions(folder), first, "That window went from old to current, which shows")
        XCTAssertTrue(store.presentationStatus(for: .claude, at: .now).isStale)
        let before = revisions(folder)
        for step in 2..<20 { await turn(Double(step)) }
        XCTAssertEqual(observed(), start.addingTimeInterval(19))
        XCTAssertEqual(revisions(folder), before, "Old before and old after, with the same numbers")
    }

    private final class RefusingCloud: RelayCloud {
        let failure: CKError
        private let count = Mutex(0)
        init(_ failure: CKError) { self.failure = failure }

        var calls: Int { count.withLock { $0 } }
        private func refuse() -> CKError {
            count.withLock { $0 += 1 }
            return failure
        }

        func accountStatus() async throws -> CKAccountStatus { throw refuse() }
        func accountFingerprint() async throws -> String { throw refuse() }
        func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws { throw refuse() }
        func publishHistory(sourceID: String, history: RelayHistory) async throws { throw refuse() }
        func alertPreferences() async throws -> AlertPreferences? { throw refuse() }
        func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution { throw refuse() }
        func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { throw refuse() }
        func saveAlert(_ alert: UsageAlert) async throws -> Bool { throw refuse() }
        func pruneEvents(now: Date) async throws { throw refuse() }
        func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws { throw refuse() }
        func resetZone() async {}
    }

    func testRepeatedTurnsWriteNothingWhileICloudCannotTakeThem() async throws {
        for failure in [CKError(.notAuthenticated), CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1800.0])] {
            let start = Date().addingTimeInterval(-600)
            let client = ResumedSession(reading(70, at: start))
            let folder = makeFolder(), cloud = RefusingCloud(failure)
            let store = codingStore(client, folder: folder, relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud))
            defer { store.stop() }
            await store.refresh(force: true)
            await answer(client, store, 82, at: start.addingTimeInterval(1))
            await store.share()
            await store.maintenance?.value
            let before = revisions(folder), calls = cloud.calls
            for step in 2..<20 { await answer(client, store, 82, at: start.addingTimeInterval(Double(step))) }
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(revisions(folder), before, "\(failure.code)")
            XCTAssertEqual(cloud.calls, calls, "\(failure.code)")
        }
    }

    func testAnAlertThatWasWaitingGoesOutOnAnAnswerWithTheSameUsage() async throws {
        let start = Date().addingTimeInterval(-600)
        let client = ResumedSession(reading(70, at: start))
        let cloud = StandInCloud()
        let store = codingStore(client, folder: makeFolder(), cloud: cloud)
        defer { store.stop() }
        store.settings.alertPreferences.quietHours = true
        store.settings.alertPreferences.timeZoneID = "UTC"
        store.currentTimeZone = { TimeZone(identifier: "UTC")! }
        let hour = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: .now).hour!
        store.settings.alertPreferences.quietStartHour = (hour + 23) % 24
        store.settings.alertPreferences.quietEndHour = (hour + 2) % 24
        store.settings.alertPreferences.limitRunsOut = false
        await store.refresh(force: true)
        await answer(client, store, 82, at: start.addingTimeInterval(5))
        await store.share()
        XCTAssertEqual(cloud.savedAlerts, [], "Quiet hours hold it")

        store.settings.alertPreferences.quietHours = false
        await answer(client, store, 82, at: start.addingTimeInterval(10))
        await waitUntil { !cloud.savedAlerts.isEmpty }
        XCTAssertEqual(cloud.savedAlerts.count, 1)
    }

    private final class SlowClient: ProviderClient, @unchecked Sendable {
        let provider: Provider
        let gate = AsyncTestGate()
        private let result: QuotaSnapshot

        init(_ provider: Provider) {
            self.provider = provider
            result = QuotaSnapshot(provider: provider, usedPercent: 10, resetsAt: nil, fetchedAt: .now, primaryTitle: "Weekly", windows: [])
        }

        func fetch() async -> Result<QuotaSnapshot, ProviderError> {
            await gate.wait()
            return .success(result)
        }
    }

    func testTheProvidersStillBeingAskedLeaveTheListOneByOne() async throws {
        let cursor = SlowClient(.cursor)
        let grok = SlowClient(.grok)
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor, .grok])), clients: [grok, cursor],
                               cache: SnapshotCache(directory: makeFolder()))
        defer { store.stop(); cursor.gate.open(); grok.gate.open() }
        XCTAssertEqual(store.checkingProviders, [])
        let began = Date()
        let round = Task { await store.refresh(force: true) }
        await waitUntil { store.checkingProviders.count == 2 }
        XCTAssertEqual(store.checkingProviders, store.popoverProviders, "In the popover's order")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(store.checkingSince[.grok]), began)
        cursor.gate.open()
        await waitUntil { store.checkingProviders == [.grok] }
        XCTAssertEqual(store.checkingProviders, [.grok])
        XCTAssertTrue(store.isRefreshing)
        grok.gate.open()
        await round.value
        XCTAssertEqual(store.checkingProviders, [])
        XCTAssertFalse(store.isRefreshing)
    }
}
