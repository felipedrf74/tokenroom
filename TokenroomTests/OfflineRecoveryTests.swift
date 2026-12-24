import CloudKit
import Synchronization
import XCTest
@testable import Tokenroom

@MainActor
final class OfflineRecoveryTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        Outage.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Outage.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
    }

    override func tearDown() async throws {
        TokenroomHTTP.overrideSession(nil)
        Outage.reset()
        try await super.tearDown()
    }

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

    private func snapshot(_ provider: Provider, used: Double = 40, at date: Date = .now) -> QuotaSnapshot {
        QuotaSnapshot(provider: provider, usedPercent: used, resetsAt: nil, fetchedAt: date, primaryTitle: "Weekly",
                      windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)])
    }

    private func makeStore(_ clients: [any ProviderClient], relay: RelayPublisher? = nil) -> QuotaStore {
        QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: clients.map(\.provider))), clients: clients,
                   cache: SnapshotCache(directory: makeFolder()), relay: relay)
    }

    func testALocalAnswerDoesNotCancelAnyonesOfflineRetry() async throws {
        Outage.isOffline = { _ in true }
        let claude = NetworkClient(.claude, reading: snapshot(.claude), saved: snapshot(.claude, used: 12, at: .now.addingTimeInterval(-600)))
        let org = NetworkClient(.anthropicOrg, reading: snapshot(.anthropicOrg))
        let agy = LocalClient(provider: .antigravity, result: .failure(.notEntitled("Install agy")))
        let store = makeStore([claude, org, agy])
        let gate = TestGate()
        store.waitBeforeOfflineRetry = { await gate.wait() }
        defer { gate.open(); store.stop() }

        await store.refresh(force: true)
        XCTAssertEqual(store.statuses[.claude]?.snapshot?.usedPercent, 12, "The saved reading still shows while offline")
        let retry = try XCTUnwrap(store.offlineRetry, "A saved reading and a missing CLI say nothing about the network")
        Outage.isOffline = { _ in false }
        gate.open()
        await retry.value

        XCTAssertEqual([claude.calls, org.calls, agy.calls], [2, 2, 1])
        XCTAssertEqual(store.statuses[.claude]?.snapshot?.usedPercent, 40)
        XCTAssertEqual(store.statuses[.anthropicOrg]?.snapshot?.usedPercent, 40, "Its 15 minutes don't count from a call that never left the Mac")
        XCTAssertNil(store.offlineRetry)
    }

    func testAnAnswerSomewhereElseDoesNotCancelAnOfflineRetry() async throws {
        Outage.isOffline = { $0.hasSuffix(Provider.anthropicOrg.rawValue) }
        let org = NetworkClient(.anthropicOrg, reading: snapshot(.anthropicOrg))
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let store = makeStore([org, cursor])
        let gate = TestGate()
        store.waitBeforeOfflineRetry = { await gate.wait() }
        defer { gate.open(); store.stop() }

        await store.refresh(force: true)
        let retry = try XCTUnwrap(store.offlineRetry, "Cursor's answer says nothing about the call that failed")
        Outage.isOffline = { _ in false }
        gate.open()
        await retry.value
        XCTAssertEqual([org.calls, cursor.calls], [2, 1], "Only the provider that never got out is asked again")
        XCTAssertNil(store.offlineRetry)
    }

    func testAProviderWhoseServerAnsweredKeepsItsSpacing() async throws {
        Outage.isOffline = { $0.hasSuffix("second") }
        let org = NetworkClient(.anthropicOrg, reading: snapshot(.anthropicOrg), paths: ["first", "second"])
        let store = makeStore([org])
        store.waitBeforeOfflineRetry = {}
        defer { store.stop() }
        await store.refresh(force: true)
        XCTAssertNil(store.offlineRetry, "Its server was called, so its 15 minutes hold")
        await store.refresh(force: true)
        XCTAssertEqual(org.calls, 1)
    }

    private func envelope(at date: Date) -> RelayEnvelope {
        RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: date,
                      providers: [RelayProvider(provider: .cursor, status: .live(snapshot(.cursor, at: date)), checkedAt: date)])
    }

    private func wait(after publisher: RelayPublisher, at now: Date) throws -> TimeInterval {
        try XCTUnwrap(publisher.nextPublishDate(envelope(at: now), now: now)).timeIntervalSince(now)
    }

    func testALostConnectionToICloudIsTriedAgainInSecondsThenLessOften() async throws {
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkUnavailable)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        var now = Date()
        for expected in [15.0, 30, 60, 120, 240, 300, 300] {
            await publisher.publish(envelope(at: now), now: now)
            let next = try wait(after: publisher, at: now)
            XCTAssertEqual(next, expected, accuracy: 2)
            now += next
        }
        XCTAssertEqual(cloud.publishStarts, 7)
        cloud.publishFailure = nil
        await publisher.publish(envelope(at: now), now: now)
        XCTAssertEqual(cloud.envelopes.count, 1)
        cloud.publishFailure = CKError(.networkFailure)
        now += 600
        await publisher.publish(envelope(at: now), now: now)
        XCTAssertEqual(try wait(after: publisher, at: now), 15, accuracy: 2, "A send that landed starts the count over")
    }

    func testAnICloudCallThatTimesOutIsTriedAgainInSeconds() async throws {
        let cloud = StandInCloud(holdsPublishes: 1)
        defer { cloud.release() }
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud, iCloudBudget: 0.05)
        let now = Date()
        await publisher.publish(envelope(at: now), now: now)
        XCTAssertEqual(try wait(after: publisher, at: now), 15, accuracy: 3)
    }

    func testAWaitICloudAskedForIsNeverShortened() async throws {
        for code in [CKError.Code.requestRateLimited, .zoneBusy, .serviceUnavailable, .networkFailure] {
            let cloud = StandInCloud()
            cloud.publishFailure = CKError(code, userInfo: [CKErrorRetryAfterKey: 420.0])
            let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
            let now = Date()
            await publisher.publish(envelope(at: now), now: now)
            XCTAssertEqual(try wait(after: publisher, at: now), 420, accuracy: 2)
        }
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.serviceUnavailable)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        await publisher.publish(envelope(at: now), now: now)
        XCTAssertEqual(try wait(after: publisher, at: now), 300, accuracy: 2, "iCloud answered, so this isn't a lost connection")
    }

    func testSigningInToICloudSendsTheReadingsWithoutAnotherCheck() async throws {
        let cloud = AccountCloud()
        let cursor = LocalClient(provider: .cursor, result: .success(snapshot(.cursor)))
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let store = makeStore([cursor], relay: publisher)
        defer { store.stop() }
        await store.refresh(force: true)
        XCTAssertEqual(cloud.sent, 1)

        cloud.isSignedIn = false
        store.accountChanged()
        await waitUntil { publisher.state == .noAccount }
        XCTAssertEqual(publisher.state, .noAccount)

        cloud.isSignedIn = true
        store.accountChanged()
        await waitUntil { if case .sent = publisher.state { true } else { false } }
        XCTAssertEqual(cloud.sent, 2, "The account has none of this Mac's readings until they are sent to it")
        guard case .sent = publisher.state else { return XCTFail("Settings still says \(publisher.statusText)") }
        XCTAssertEqual(cursor.calls, 1)
    }

    func testAnAccountNoticeBeforeTheFirstCheckSendsNothingYet() async throws {
        let cloud = AccountCloud()
        let store = makeStore([LocalClient(provider: .cursor, result: .success(snapshot(.cursor)))],
                              relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud))
        defer { store.stop() }
        store.accountChanged()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(cloud.sent, 0, "A card that is still loading isn't a reading")
        await store.refresh(force: true)
        XCTAssertEqual(cloud.sent, 1)
    }

    func testANewICloudAccountNeverServesTheWaitOfTheOldOne() async throws {
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1800.0])
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let store = makeStore([LocalClient(provider: .cursor, result: .success(snapshot(.cursor)))], relay: publisher)
        defer { store.stop() }
        await store.refresh(force: true)
        XCTAssertEqual(cloud.publishStarts, 1)
        await store.share()
        XCTAssertEqual(cloud.publishStarts, 1, "The same account waits")

        cloud.publishFailure = nil
        store.accountChanged()
        await waitUntil { if case .sent = publisher.state { true } else { false } }
        XCTAssertEqual(cloud.envelopes.count, 1, "The new account was never asked to wait")
        guard case .sent = publisher.state else { return XCTFail("Settings still says \(publisher.statusText)") }
    }

    func testAnAnswerMeantForTheOldICloudAccountNeverHoldsTheNewOne() async throws {
        let cloud = StandInCloud(holdsPublishes: 1)
        defer { cloud.release() }
        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1800.0])
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let now = Date()
        let old = Task { await publisher.publish(envelope(at: now), now: now) }
        await waitUntil { cloud.publishStarts == 1 }
        publisher.accountChanged()
        cloud.release()
        await old.value
        cloud.publishFailure = nil
        await publisher.publish(envelope(at: now), now: now.addingTimeInterval(1))
        XCTAssertEqual(cloud.envelopes.count, 1)
    }

    private func offline(_ clients: [any ProviderClient], relay: RelayPublisher? = nil, time: VirtualTime) async -> QuotaStore {
        Outage.isOffline = { _ in true }
        let store = makeStore(clients, relay: relay)
        store.recoveryClock = { time.now }
        store.waitBeforeRecovery = { try await time.sleep($0) }
        store.waitBeforeOfflineRetry = { try? await time.sleep(QuotaStore.offlineRetryDelay) }
        store.sharingClock = { time.now }
        store.waitBeforeSharing = { try await time.sleep($0) }
        await store.refresh(force: true)
        return store
    }

    private func isFresh(_ store: QuotaStore, _ providers: [Provider]) -> Bool {
        providers.allSatisfy { if case .live = store.statuses[$0] { true } else { false } } && store.recovery == nil
    }

    func testReadingsAreFreshTwoSecondsAfterTheNetworkReturnsAndNobodyIsCalledTwice() async throws {
        let time = VirtualTime()
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let org = NetworkClient(.anthropicOrg, reading: snapshot(.anthropicOrg))
        let agy = LocalClient(provider: .antigravity, result: .success(snapshot(.antigravity)))
        let store = await offline([cursor, org, agy], time: time)
        defer { store.stop() }
        await time.advance(by: 20)
        XCTAssertEqual([cursor.calls, org.calls], [1, 1])

        Outage.isOffline = { _ in false }
        let back = time.now
        for _ in 0..<4 { store.networkReturned() }
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { self.isFresh(store, [.cursor, .anthropicOrg]) }
        XCTAssertTrue(isFresh(store, [.cursor, .anthropicOrg]))
        XCTAssertEqual(time.now.timeIntervalSince(back), 2, "Seconds from the network's return to fresh readings")

        await time.advance(by: 60)
        await store.offlineRetry?.value
        store.networkReturned()
        XCTAssertNil(store.recovery, "Nothing is left to recover")
        XCTAssertEqual([cursor.calls, org.calls, agy.calls], [2, 2, 1], "One call each for the providers that never got out, none for the others")
    }

    func testAFlappingNetworkIsTriedOnceEveryFifteenSeconds() async throws {
        let time = VirtualTime()
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let store = await offline([cursor], time: time)
        store.waitBeforeOfflineRetry = { try? await time.sleep(3600) }
        defer { store.stop() }
        let start = time.now
        for _ in 0..<60 {
            store.networkReturned()
            await time.advance(by: 1)
            await waitUntil { !store.isRefreshing }
        }
        XCTAssertEqual(time.now.timeIntervalSince(start), 60)
        XCTAssertLessThanOrEqual(cursor.calls, 7, "The first check, the 45-second retry and one every 15 seconds")
        XCTAssertGreaterThanOrEqual(cursor.calls, 4)
    }

    func testTheReturnOfTheNetworkKeepsSpacingAndRetryAfter() async throws {
        let time = VirtualTime()
        let claude = NetworkClient(.claude, reading: snapshot(.claude))
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let devin = LocalClient(provider: .devin, result: .failure(.rateLimited(until: .now.addingTimeInterval(600))))
        let store = makeStore([claude, cursor, devin])
        store.recoveryClock = { time.now }
        store.waitBeforeRecovery = { try await time.sleep($0) }
        store.waitBeforeOfflineRetry = { try? await time.sleep(3600) }
        defer { store.stop() }
        await store.refresh(force: true)
        Outage.isOffline = { _ in true }
        await store.refresh(force: true)
        XCTAssertEqual([claude.calls, cursor.calls, devin.calls], [1, 2, 1])
        Outage.isOffline = { _ in false }
        store.networkReturned()
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { store.recovery == nil }
        XCTAssertEqual([claude.calls, cursor.calls, devin.calls], [1, 3, 1])
    }

    func testAnICloudSendLostOfflineGoesOutWhenTheNetworkReturns() async throws {
        let time = VirtualTime()
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkUnavailable)
        let agy = LocalClient(provider: .antigravity, result: .success(snapshot(.antigravity)))
        let store = await offline([agy], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud), time: time)
        defer { store.stop() }
        XCTAssertEqual(cloud.publishStarts, 1)
        cloud.publishFailure = nil
        store.networkReturned()
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { cloud.envelopes.count == 1 && store.recovery == nil }
        XCTAssertEqual(cloud.envelopes.count, 1)
        XCTAssertEqual(agy.calls, 1)

        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 900.0])
        await time.advance(by: 700)
        await store.share()
        let starts = cloud.publishStarts
        cloud.publishFailure = nil
        store.networkReturned()
        XCTAssertNil(store.recovery, "A wait iCloud asked for isn't the network's to end")
        await store.share()
        XCTAssertEqual(cloud.publishStarts, starts)
    }

    private func flap(_ store: QuotaStore, _ time: VirtualTime, for seconds: TimeInterval) async {
        let end = time.now.addingTimeInterval(seconds)
        let armed = Mutex(0)
        store.waitBeforeRecovery = { seconds in
            armed.withLock { $0 += 1 }
            try await time.sleep(seconds)
        }
        while time.now < end {
            let before = armed.withLock { $0 }
            store.networkReturned()
            await waitUntil { armed.withLock { $0 } > before }
            await time.advance(by: QuotaStore.recoverySpacing)
            await waitUntil { store.recovery == nil && !store.isRefreshing }
        }
    }

    func testAFlappingNetworkNeverResetsTheICloudBackoff() async throws {
        let time = VirtualTime()
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkUnavailable)
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        let store = await offline([cursor], relay: publisher, time: time)
        defer { store.stop() }
        await flap(store, time, for: 600)
        XCTAssertLessThanOrEqual(cloud.publishStarts, 7, "The first send, one when the network first says it is back, then 30, 60, 120 and 240 seconds apart")
        XCTAssertGreaterThanOrEqual(cloud.publishStarts, 4)

        cloud.publishFailure = nil
        Outage.isOffline = { _ in false }
        let back = time.now
        await flap(store, time, for: 1)
        await waitUntil { cloud.envelopes.count == 1 }
        XCTAssertEqual(cloud.envelopes.count, 1, "A provider that got out proves the network is back, so iCloud doesn't wait")
        XCTAssertLessThanOrEqual(time.now.timeIntervalSince(back), QuotaStore.recoverySpacing)
    }

    func testAFlappingNetworkNeverStartsTheOfflineRetryAgain() async throws {
        let time = VirtualTime()
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let store = await offline([cursor], time: time)
        defer { store.stop() }
        XCTAssertNotNil(store.offlineRetry)
        await time.advance(by: QuotaStore.offlineRetryDelay + 1)
        await waitUntil { store.offlineRetry == nil }
        XCTAssertNil(store.offlineRetry)
        XCTAssertEqual(cursor.calls, 2)

        store.networkReturned()
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { store.recovery == nil }
        XCTAssertEqual(cursor.calls, 3)
        XCTAssertNil(store.offlineRetry, "The network's own notices bring the next tries")

        await store.refresh(force: true)
        XCTAssertNotNil(store.offlineRetry, "A check that isn't an answer to a notice still gets its retry")
    }

    func testTheFirstReturnOfTheNetworkEndsAnICloudWaitThatHadGrown() async throws {
        let time = VirtualTime()
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkUnavailable)
        let agy = LocalClient(provider: .antigravity, result: .success(snapshot(.antigravity)))
        let store = await offline([agy], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud), time: time)
        defer { store.stop() }
        for _ in 0..<4 {
            await time.advance(by: RelayPublisher.minimumInterval + 1)
            await store.share()
        }
        await waitUntil { !time.naps.isEmpty }
        if let left = time.naps.max(), left <= 200 { await time.advance(by: left) }
        await waitUntil { time.naps.contains { $0 > 200 } }
        XCTAssertTrue(time.naps.contains { $0 > 200 }, "Minutes are left of its wait")
        cloud.publishFailure = nil
        let back = time.now
        store.networkReturned()
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { cloud.envelopes.count == 1 }
        XCTAssertEqual(cloud.envelopes.count, 1)
        XCTAssertEqual(time.now.timeIntervalSince(back), 2)
    }

    func testNothingIsSentWhileTheMacSleepsAndAWakeWithTheNetworkSendsAtOnce() async throws {
        let time = VirtualTime(), cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkUnavailable)
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let store = await offline([cursor], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud), time: time)
        defer { store.stop() }
        for _ in 0..<4 {
            await time.advance(by: RelayPublisher.minimumInterval + 1)
            await store.share()
        }
        store.networkReturned()
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { store.recovery == nil && !store.isRefreshing }
        let starts = cloud.publishStarts, calls = cursor.calls

        store.willSleep()
        cloud.publishFailure = nil
        Outage.isOffline = { _ in false }
        store.networkReturned()
        await time.advance(by: 60)
        await store.share()
        store.accountChanged()
        await store.refresh(force: true)
        await time.advance(by: 60)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual([cloud.publishStarts, cursor.calls], [starts, calls], "Asleep")

        store.didWake()
        await store.refresh(force: true)
        XCTAssertEqual(cloud.envelopes.count, 1, "At once, not when the wait from before the sleep ends")
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.state, "live")
    }

    func testAWakeSendsAtOnceEvenWhenNoProviderUsesTheNetwork() async throws {
        let time = VirtualTime(), cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkUnavailable)
        let agy = LocalClient(provider: .antigravity, result: .success(snapshot(.antigravity)))
        let store = await offline([agy], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud), time: time)
        defer { store.stop() }
        store.willSleep()
        store.didWake()
        await store.refresh(force: true)
        XCTAssertEqual(cloud.publishStarts, 2, "Nobody knows what the network is like after a sleep, so it is tried")
        cloud.publishFailure = nil
        store.networkReturned()
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { cloud.envelopes.count == 1 }
        XCTAssertEqual(cloud.envelopes.count, 1, "The wake's own try doesn't use up the one for the network's return")
    }

    func testAWakeKeepsAWaitICloudAskedFor() async throws {
        let time = VirtualTime(), cloud = StandInCloud()
        cloud.publishFailure = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 1800.0])
        let store = await offline([NetworkClient(.cursor, reading: snapshot(.cursor))], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud), time: time)
        defer { store.stop() }
        cloud.publishFailure = nil
        Outage.isOffline = { _ in false }
        store.willSleep()
        store.didWake()
        await store.refresh(force: true)
        XCTAssertEqual(cloud.publishStarts, 1)
    }

    func testANetworkThatReturnedDuringTheSleepIsTriedAgainSecondsAfterAWakeThatCameTooSoon() async throws {
        let time = VirtualTime(), cloud = StandInCloud()
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let store = await offline([cursor], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud), time: time)
        defer { store.stop() }
        store.willSleep()
        await time.advance(by: 600)
        store.networkReturned()
        await time.advance(by: 600)
        let woke = time.now
        store.didWake()
        await store.refresh(force: true)
        Outage.isOffline = { _ in false }
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        await time.advance(by: QuotaStore.networkSettles)
        await waitUntil { self.isFresh(store, [.cursor]) }
        XCTAssertTrue(isFresh(store, [.cursor]))
        XCTAssertEqual(time.now.timeIntervalSince(woke), 2)
    }

    func testSleepStopsASendBeforeItsNextRequest() async throws {
        let time = VirtualTime(), cloud = StandInCloud(holdsPublishes: 1)
        defer { cloud.release() }
        let agy = LocalClient(provider: .antigravity, result: .success(snapshot(.antigravity)))
        let store = makeStore([agy], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud))
        store.sharingClock = { time.now }
        defer { store.stop() }
        let round = Task { await store.refresh(force: true) }
        await waitUntil { cloud.publishStarts == 1 }
        store.willSleep()
        await round.value
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(cloud.preferenceReads, 0)
    }

    func testAnICloudAccountChangedDuringASleepGetsTheReadingsOnWake() async throws {
        let cloud = StandInCloud()
        let store = makeStore([LocalClient(provider: .cursor, result: .success(snapshot(.cursor)))], relay: RelayPublisher(defaults: makeDefaults(), cloud: cloud))
        store.waitForDemandPoll = { _ in try await Task.sleep(for: .seconds(3600)) }
        store.startDemandWatch()
        defer { store.stop() }
        await store.refresh(force: true)
        XCTAssertEqual(cloud.envelopes.count, 1)
        store.willSleep()
        try await Task.sleep(for: .milliseconds(50))
        NotificationCenter.default.post(name: .CKAccountChanged, object: nil)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(cloud.envelopes.count, 1)
        store.didWake()
        await store.refresh(force: true)
        XCTAssertEqual(cloud.envelopes.count, 2)
    }

    func testANewICloudAccountStartsItsOwnCountOfLostConnections() async throws {
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkUnavailable)
        let publisher = RelayPublisher(defaults: makeDefaults(), cloud: cloud)
        var now = Date()
        for _ in 0..<4 {
            await publisher.publish(envelope(at: now), now: now)
            now += RelayPublisher.minimumInterval + 1
        }
        publisher.connectionReturned()
        XCTAssertFalse(publisher.triesOnReturn)
        publisher.accountChanged()
        await publisher.publish(envelope(at: now), now: now)
        XCTAssertEqual(try wait(after: publisher, at: now), RelayPublisher.connectionRetry, accuracy: 2)
        XCTAssertTrue(publisher.triesOnReturn)
    }

    func testSleepForgetsTheRecovery() async throws {
        let time = VirtualTime()
        let cursor = NetworkClient(.cursor, reading: snapshot(.cursor))
        let store = await offline([cursor], time: time)
        defer { store.stop() }
        store.networkReturned()
        await waitUntil { time.naps.contains(QuotaStore.networkSettles) }
        store.willSleep()
        await time.advance(by: 100)
        store.networkReturned()
        await time.advance(by: 100)
        XCTAssertEqual(cursor.calls, 1)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private final class AccountCloud: RelayCloud {
    private let state = Mutex((isSignedIn: true, sent: 0))

    var isSignedIn: Bool {
        get { state.withLock { $0.isSignedIn } }
        set { state.withLock { $0.isSignedIn = newValue } }
    }

    var sent: Int { state.withLock { $0.sent } }

    private func requireAccount() throws {
        guard isSignedIn else { throw CKError(.notAuthenticated) }
    }

    func accountStatus() async throws -> CKAccountStatus { isSignedIn ? .available : .noAccount }
    func accountFingerprint() async throws -> String { "test" }
    func publish(sourceID: String, kind: String, label: String, envelope: RelayEnvelope) async throws {
        try requireAccount()
        state.withLock { $0.sent += 1 }
    }
    func publishHistory(sourceID: String, history: RelayHistory) async throws { try requireAccount() }
    func alertPreferences() async throws -> AlertPreferences? { try requireAccount(); return nil }
    func syncAlertPreferences(base: AlertPreferences?, local: AlertPreferences) async throws -> AlertPreferencesSync.Resolution {
        try requireAccount()
        return .init(preferences: local, needsPublish: false)
    }
    func wentOutOnANeighbouringDay(_ alert: UsageAlert, now: Date) async throws -> Bool { false }
    func saveAlert(_ alert: UsageAlert) async throws -> Bool { true }
    func pruneEvents(now: Date) async throws {}
    func saveEvent(id: String, provider: String, level: Int, title: String, body: String, resetsAt: Date?, kind: String, key: String) async throws {}
    func resetZone() async {}
}

@MainActor
final class VirtualTime {
    private(set) var now = Date()
    private var sleepers: [UUID: (due: Date, seconds: TimeInterval, continuation: CheckedContinuation<Void, any Error>)] = [:]

    var naps: [TimeInterval] { sleepers.values.map(\.seconds) }

    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                sleepers[id] = (due: now.addingTimeInterval(seconds), seconds: seconds, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in self.wake(id) }
        }
    }

    private func wake(_ id: UUID) { sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError()) }

    func advance(by seconds: TimeInterval) async {
        let target = now.addingTimeInterval(seconds)
        while let next = sleepers.filter({ $0.value.due <= target }).min(by: { $0.value.due < $1.value.due }) {
            now = max(now, next.value.due)
            sleepers.removeValue(forKey: next.key)?.continuation.resume()
            for _ in 0..<20 { await Task.yield() }
        }
        now = target
        for _ in 0..<20 { await Task.yield() }
    }
}

final class Outage: URLProtocol, @unchecked Sendable {
    private static let rule = Mutex<@Sendable (String) -> Bool>({ _ in false })

    static var isOffline: @Sendable (String) -> Bool {
        get { rule.withLock { $0 } }
        set { rule.withLock { $0 = newValue } }
    }

    static func reset() { isOffline = { _ in false } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard !Self.isOffline(request.url!.path()) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class NetworkClient: ProviderClient {
    let provider: Provider
    private let reading: QuotaSnapshot
    private let saved: QuotaSnapshot?
    private let paths: [String]
    private let count = Mutex(0)

    init(_ provider: Provider, reading: QuotaSnapshot, saved: QuotaSnapshot? = nil, paths: [String]? = nil) {
        self.provider = provider
        self.reading = reading
        self.saved = saved
        self.paths = paths ?? [provider.rawValue]
    }

    var calls: Int { count.withLock { $0 } }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        count.withLock { $0 += 1 }
        do {
            for path in paths {
                _ = try await TokenroomHTTP.get(URL(string: "https://usage.example.invalid/\(path)")!, token: nil, provider: provider)
            }
            return .success(reading)
        } catch {
            return saved.map { .success($0) } ?? .failure(error as? ProviderError ?? .unreachable)
        }
    }
}

private final class LocalClient: ProviderClient {
    let provider: Provider
    private let result: Result<QuotaSnapshot, ProviderError>
    private let count = Mutex(0)

    init(provider: Provider, result: Result<QuotaSnapshot, ProviderError>) {
        self.provider = provider
        self.result = result
    }

    var calls: Int { count.withLock { $0 } }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        count.withLock { $0 += 1 }
        return result
    }
}
