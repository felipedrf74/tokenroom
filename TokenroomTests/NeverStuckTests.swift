import CloudKit
import Synchronization
import XCTest
@testable import Tokenroom

@MainActor
final class NeverStuckTests: XCTestCase {
    private func makeDefaults(enabled: [Provider] = []) -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: Int.random(in: 0..<1_000_000))
        addTeardownBlock { TestDefaults.remove(name) }
        defaults.set(enabled.map(\.rawValue), forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue), forKey: "knownProviders")
        return defaults
    }

    private func envelope(used: Double = 40, at date: Date) -> RelayEnvelope {
        RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: date,
                      providers: [RelayProvider(provider: .cursor, status: .live(CountingClient.reading(.cursor, used: used, at: date)), checkedAt: date)])
    }

    private func sleepingMac() async -> (store: QuotaStore, cursor: CountingClient, devin: CountingClient, cloud: MoodyCloud, relay: RelayPublisher) {
        let cursor = CountingClient(.cursor), devin = CountingClient(.devin), cloud = MoodyCloud()
        let relay = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor, .devin])), clients: [cursor, devin],
                               cache: SnapshotCache(directory: folder), relay: relay)
        store.waitToProveAwake = { _ in try await Task.sleep(for: .seconds(3600)) }
        addTeardownBlock { @MainActor in store.stop() }
        await store.refresh(force: true)
        store.willSleep()
        await store.refresh(force: true)
        XCTAssertEqual([cursor.calls, devin.calls, cloud.sends], [1, 1, 1], "Nothing goes out while the Mac sleeps")
        return (store, cursor, devin, cloud, relay)
    }

    func testARefreshTheUserAsksForEndsASleepNobodyAnnouncedTheEndOf() async {
        let mac = await sleepingMac()
        await mac.store.refreshNow([.cursor])
        XCTAssertEqual([mac.cursor.calls, mac.devin.calls], [2, 2], "The other readings are from before the sleep too")
        await mac.store.refreshNow([.cursor])
        XCTAssertEqual([mac.cursor.calls, mac.devin.calls], [3, 2], "Awake, only the one asked for")
    }

    func testOpeningThePopoverEndsTheSleep() async {
        let mac = await sleepingMac()
        await mac.store.refreshIfStale()
        XCTAssertEqual([mac.cursor.calls, mac.devin.calls], [2, 2])
    }

    func testALoginOrASettingThatChangesEndsTheSleep() async {
        let login = await sleepingMac()
        await login.store.credentialsChanged(for: .cursor)
        XCTAssertEqual([login.cursor.calls, login.devin.calls], [2, 2])

        let provider = await sleepingMac()
        await provider.store.setEnabled(.devin, false)?.value
        XCTAssertEqual([provider.cursor.calls, provider.devin.calls], [2, 1])

        let interval = await sleepingMac()
        interval.store.setRefreshMinutes(5)
        await waitUntil { interval.cursor.calls == 2 }
        XCTAssertEqual(interval.cursor.calls, 2)

        let sync = await sleepingMac()
        sync.relay.isEnabled = false
        sync.relay.isEnabled = true
        await waitUntil { sync.cloud.sends == 2 }
        XCTAssertEqual([sync.cursor.calls, sync.cloud.sends], [2, 2])
    }

    func testAScreenThatWakesAndTheWakeNoticeAfterItCheckOnlyOnce() async {
        let mac = await sleepingMac()
        mac.store.macIsInUse()
        mac.store.macWoke()
        mac.store.macIsInUse()
        await waitUntil { mac.cursor.calls > 1 && !mac.store.isRefreshing }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual([mac.cursor.calls, mac.devin.calls], [2, 2])
    }

    func testTheNoticesOfAnAwakeMacAreHeard() async {
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            let cursor = CountingClient(.cursor)
            let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor])), clients: [cursor],
                                   cache: SnapshotCache(directory: URL(fileURLWithPath: "/dev/null/none")))
            store.start()
            defer { store.stop() }
            await waitUntil { cursor.calls == 1 && !store.isRefreshing }
            store.willSleep()
            NSWorkspace.shared.notificationCenter.post(name: name, object: nil)
            await waitUntil { cursor.calls == 2 }
            XCTAssertEqual(cursor.calls, 2, name.rawValue)
        }
    }

    func testAMacThatRunsForTwoMinutesWithoutSleepingIsAwake() async {
        let mac = await sleepingMac()
        let slept = Mutex<TimeInterval>(0), waits = Mutex<[TimeInterval]>([])
        mac.store.timeAsleep = { slept.withLock { $0 } }
        mac.store.waitToProveAwake = { seconds in
            let round = waits.withLock { waits in
                waits.append(seconds)
                return waits.count
            }
            if round < 3 { slept.withLock { $0 += 900 } }
        }
        mac.store.willSleep()
        await waitUntil { mac.cursor.calls == 2 }
        XCTAssertEqual(mac.cursor.calls, 2)
        XCTAssertEqual(waits.withLock { $0 }, [120, 120, 120], "Asleep during the first two, so they prove nothing")
    }

    func testANewICloudAccountNeverKeepsWhatWasSaidOfTheOldOne() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for failure in [CKError(.notAuthenticated), CKError(.quotaExceeded), CKError(.permissionFailure), CKError(.networkUnavailable)] {
            let cloud = MoodyCloud()
            cloud.failure = failure
            let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
            await publisher.publish(envelope(at: now), now: now)
            cloud.failure = nil
            publisher.accountChanged()
            XCTAssertEqual(publisher.state, .waiting, "\(failure.code)")
            XCTAssertTrue(publisher.canSend(now: now))
            XCTAssertEqual(publisher.nextPublishDate(envelope(at: now), now: now), now)
        }
        let off = RelayPublisher(defaults: makeDefaults(), cloud: MoodyCloud())
        off.isEnabled = false
        off.accountChanged()
        XCTAssertEqual(off.state, .off)
        let absent = RelayPublisher(defaults: makeDefaults(), cloud: nil)
        absent.accountChanged()
        XCTAssertEqual(absent.state, .unavailable)
    }

    func testAnICloudAccountThatCouldNotBeDeterminedIsAskedAgainInSeconds() async throws {
        let cloud = MoodyCloud(), now = Date(timeIntervalSince1970: 1_800_000_000)
        cloud.failure = CKError(.notAuthenticated)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        await publisher.publish(envelope(at: now), now: now)
        XCTAssertEqual(publisher.state, .noAccount)
        cloud.failure = nil
        cloud.status = .couldNotDetermine
        await publisher.publish(envelope(at: now), now: now)
        let next = try XCTUnwrap(publisher.nextPublishDate(envelope(at: now), now: now))
        XCTAssertEqual(next.timeIntervalSince(now), RelayPublisher.connectionRetry, accuracy: 2)
        XCTAssertTrue(publisher.triesOnReturn, "The network's return is a good moment to ask")

        cloud.status = .available
        await publisher.publish(envelope(at: next), now: next)
        XCTAssertEqual(publisher.state, .sent(next))
    }

    func testAnICloudAccountThatNeedsTheUserSaysSo() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for status in [CKAccountStatus.restricted, .temporarilyUnavailable] {
            let cloud = MoodyCloud()
            cloud.failure = CKError(.notAuthenticated)
            let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
            await publisher.publish(envelope(at: now), now: now)
            cloud.failure = nil
            cloud.status = status
            await publisher.publish(envelope(at: now), now: now)
            guard case .paused = publisher.state else { return XCTFail("\(publisher.state)") }
        }
    }

    func testASendThatLandsAfterTheAccountChangedSaysNothingOfTheNewOne() async {
        let cloud = StandInCloud(holdsPublishes: 1), now = Date(timeIntervalSince1970: 1_800_000_000)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let sending = Task { await publisher.publish(envelope(at: now), now: now) }
        await waitUntil { cloud.publishStarts == 1 }
        publisher.accountChanged()
        cloud.release()
        await sending.value
        XCTAssertEqual(publisher.state, .waiting)
        XCTAssertEqual(publisher.nextPublishDate(envelope(at: now), now: now), now)
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    private var history: RelayHistory { RelayHistory(series: ["cursor/weekly": UsageHistory(endingAt: start)]) }

    private func publisherWhoseHistoryFailed(_ failure: CKError) async -> (RelayPublisher, MoodyCloud) {
        let cloud = MoodyCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        await publisher.publish(envelope(at: start), now: start)
        cloud.historyFailure = failure
        await publisher.publishHistory(history, now: at(1))
        cloud.historyFailure = nil
        return (publisher, cloud)
    }

    func testAWaitThatEndsTakesItsFailureWithItSoChangesAndLiveAnswersStillGo() async {
        for end in [{ $0.connectionReturned() }, { $0.connectionReturned(isProven: true) }, { $0.didWake() }] as [@MainActor (RelayPublisher) -> Void] {
            let (publisher, _) = await publisherWhoseHistoryFailed(CKError(.networkUnavailable))
            guard case .failed(_, .at) = publisher.state else { return XCTFail("\(publisher.state)") }
            end(publisher)
            XCTAssertEqual(publisher.state, .sent(start))
            var changed = envelope(used: 55, at: at(10))
            XCTAssertEqual(publisher.nextPublishDate(changed, now: at(10)), at(RelayPublishPolicy.minimumInterval))
            publisher.noteActivity(now: at(10))
            XCTAssertEqual(publisher.nextPublishDate(changed, now: at(10)), at(RelayPublishPolicy.activityInterval))
            changed.live = RelayLive(served: ["iphone": at(10)], until: at(120))
            XCTAssertEqual(publisher.nextPublishDate(changed, now: at(10)), at(10), "Someone is watching")
        }
    }

    func testAFailureIsTriedAgainWhenItSaysEvenWhenNoReadingChanged() async throws {
        let (publisher, cloud) = await publisherWhoseHistoryFailed(CKError(.networkUnavailable))
        let next = try XCTUnwrap(publisher.nextPublishDate(envelope(at: start), now: at(2)))
        XCTAssertEqual(next, at(RelayPublishPolicy.statusInterval))
        await publisher.publish(envelope(at: start), now: next)
        XCTAssertEqual(publisher.state, .sent(next))
        XCTAssertEqual(cloud.sends, 2)
        XCTAssertNil(publisher.nextPublishDate(envelope(at: start), now: next))
    }

    func testAnErrorNobodyKnowsLeavesTheNextReadingsFreeToGo() async {
        let (publisher, _) = await publisherWhoseHistoryFailed(CKError(.invalidArguments))
        XCTAssertEqual(publisher.state, .failed("Couldn't reach iCloud.", .nextCheck))
        var changed = envelope(used: 55, at: at(10))
        changed.live = RelayLive(served: ["iphone": at(10)], until: at(120))
        XCTAssertEqual(publisher.nextPublishDate(changed, now: at(10)), at(10))

        let cloud = MoodyCloud()
        cloud.failure = CKError(.invalidArguments)
        let refused = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        await refused.publish(envelope(at: start), now: start)
        XCTAssertNil(refused.nextPublishDate(envelope(at: start), now: at(1)), "The same readings wait for the next check")
        let next = refused.nextPublishDate(changed, now: at(10))
        XCTAssertEqual(next?.timeIntervalSince(start) ?? 0, RelayPublishPolicy.statusInterval, accuracy: 2, "Others are tried, never in a loop")
        cloud.failure = nil
        await refused.publish(envelope(at: start), now: at(20))
        XCTAssertEqual(refused.state, .sent(at(20)))
    }

    func testANoticeAboutTheSameICloudAccountKeepsTheWaitICloudAskedFor() async throws {
        let cloud = MoodyCloud(), publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        await publisher.publish(envelope(at: start), now: start)
        cloud.failure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1800.0])
        await publisher.publish(envelope(used: 55, at: at(300)), now: at(300))
        cloud.failure = nil
        for notice in [400.0, 500] {
            publisher.accountChanged()
            await publisher.publish(envelope(used: 55, at: at(notice)), now: at(notice))
            let demand = await publisher.liveDemand(now: at(notice))
            XCTAssertNil(demand)
            XCTAssertEqual(cloud.sends, 1, "iCloud's wait belongs to the account, not to the notice")
            let next = try XCTUnwrap(publisher.nextPublishDate(envelope(used: 55, at: at(notice)), now: at(notice)))
            XCTAssertEqual(next.timeIntervalSince(start), 2100, accuracy: 2)
        }
        cloud.account = "another"
        publisher.accountChanged()
        await publisher.publish(envelope(used: 55, at: at(600)), now: at(600))
        XCTAssertEqual(publisher.state, .sent(at(600)))
    }

    func testACallICloudCancelledIsAWaitAndNotALoop() async throws {
        let cloud = MoodyCloud()
        cloud.failure = CKError(.operationCancelled)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        await publisher.publish(envelope(at: start), now: start)
        let next = try XCTUnwrap(publisher.nextPublishDate(envelope(at: start), now: start))
        XCTAssertEqual(next.timeIntervalSince(start), RelayPublisher.connectionRetry, accuracy: 2)
    }

    func testAWaitICloudAskedForOutlivesEverythingButTheAccount() async throws {
        let cloud = MoodyCloud()
        cloud.failure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1800.0])
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        await publisher.publish(envelope(at: start), now: start)
        for failure in [CKError(.networkUnavailable), CKError(.invalidArguments), CKError(.quotaExceeded), CKError(.notAuthenticated)] {
            cloud.failure = failure
            await publisher.publish(envelope(at: start), force: true, now: at(1))
            XCTAssertFalse(publisher.canSend(now: at(1700)), "\(failure.code)")
        }
        publisher.connectionReturned(isProven: true)
        publisher.didWake()
        publisher.isEnabled = false
        publisher.isEnabled = true
        let next = try XCTUnwrap(publisher.nextPublishDate(envelope(at: start), now: at(60)))
        XCTAssertEqual(next.timeIntervalSince(start), 1800, accuracy: 2)
        cloud.failure = nil
        await publisher.publish(envelope(at: start), now: at(1700))
        await publisher.sendTestAlert(now: at(1700))
        XCTAssertEqual(cloud.sends, 0)
        await publisher.publish(envelope(at: start), now: next)
        XCTAssertEqual(publisher.state, .sent(next))
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private final class CountingClient: ProviderClient {
    let provider: Provider
    private let count = Mutex(0)

    init(_ provider: Provider) { self.provider = provider }

    var calls: Int { count.withLock { $0 } }

    static func reading(_ provider: Provider, used: Double, at date: Date) -> QuotaSnapshot {
        QuotaSnapshot(provider: provider, usedPercent: used, resetsAt: nil, fetchedAt: date, primaryTitle: "Weekly",
                      windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)])
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let calls = count.withLock { count in
            count += 1
            return count
        }
        return .success(Self.reading(provider, used: Double(calls), at: .now))
    }
}

private final class MoodyCloud: RelayCloud {
    private let state = Mutex((failure: CKError?.none, historyFailure: CKError?.none, status: CKAccountStatus.available, account: "test", sends: 0, histories: 0))

    var failure: CKError? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }
    var historyFailure: CKError? {
        get { state.withLock { $0.historyFailure } }
        set { state.withLock { $0.historyFailure = newValue } }
    }
    var status: CKAccountStatus {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }
    var account: String {
        get { state.withLock { $0.account } }
        set { state.withLock { $0.account = newValue } }
    }
    var sends: Int { state.withLock { $0.sends } }
    var histories: Int { state.withLock { $0.histories } }

    func accountStatus() async throws -> CKAccountStatus { status }
    func accountFingerprint() async throws -> String { account }
    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws {
        if let failure { throw failure }
        state.withLock { $0.sends += 1 }
    }
    func publishHistory(sourceID: String, history: RelayHistory) async throws {
        state.withLock { $0.histories += 1 }
        if let historyFailure { throw historyFailure }
    }
    func alertPreferences() async throws -> AlertPreferences? { nil }
    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution { .init(preferences: local, needsPublish: false) }
    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { false }
    func saveAlert(_ alert: UsageAlert) async throws -> Bool { true }
    func pruneEvents(now: Date) async throws {}
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws {}
    func resetZone() async {}
}
