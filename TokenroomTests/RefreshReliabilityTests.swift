import CloudKit
import XCTest
@testable import Tokenroom

final class RefreshReliabilityTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []

    override func setUp() {
        super.setUp()
        TokenroomHTTP.overrideSession(nil)
        StubURLProtocol.reset()
    }

    override func tearDown() {
        TokenroomHTTP.overrideSession(nil)
        StubURLProtocol.reset()
        suites.forEach(TestDefaults.remove)
        for folder in folders {
            try? FileManager.default.removeItem(at: folder)
        }
        suites = []
        folders = []
        super.tearDown()
    }

    private func makeDefaults(enabled: [Provider]) -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        defaults.set(enabled.map(\.rawValue), forKey: "enabledProviders")
        return defaults
    }

    private func network(status: Int = 200, failure: URLError.Code? = nil) {
        StubURLProtocol.handler = { _ in (status, Data("{}".utf8)) }
        StubURLProtocol.failure = failure.map { URLError($0) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        TokenroomHTTP.overrideSession(URLSession(configuration: configuration))
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func snapshot(_ provider: Provider, used: Double = 40, fetchedAt: Date = .now) -> QuotaSnapshot {
        QuotaSnapshot(
            provider: provider,
            usedPercent: used,
            resetsAt: fetchedAt.addingTimeInterval(86_400),
            fetchedAt: fetchedAt,
            primaryTitle: "Weekly",
            windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)]
        )
    }

    @MainActor
    private func makeStore(_ clients: [any ProviderClient], enabled: [Provider]) throws -> QuotaStore {
        QuotaStore(
            settings: AppSettings(defaults: makeDefaults(enabled: enabled)),
            clients: clients,
            cache: SnapshotCache(directory: try makeFolder())
        )
    }

    @MainActor
    func testResetRefreshTargetsOnlyTheSharedSourceAtTheBoundary() throws {
        let store = try makeStore([], enabled: [.grok, .grokBot, .cursor, .claude])
        let now = Date.now
        store.settings.sharedXSource = .grokBot
        for provider in [Provider.grok, .grokBot, .cursor, .claude] {
            var reading = snapshot(provider)
            reading.windows[0].resetsAt = provider == .claude ? now.addingTimeInterval(60) : now
            store.statuses[provider] = .live(reading)
        }
        XCTAssertEqual(store.resetProviders(after: now.addingTimeInterval(-1), through: now), [.grokBot])
        XCTAssertTrue(store.resetProviders(after: now, through: now.addingTimeInterval(1)).isEmpty)
        let retry = now.addingTimeInterval(90)
        let cached = try XCTUnwrap(store.statuses[.grokBot]?.snapshot)
        store.statuses[.grokBot] = .rateLimited(until: retry, cached: cached)
        XCTAssertFalse(store.resetProviders(after: now, through: retry.addingTimeInterval(-1)).contains(.grokBot))
        XCTAssertEqual(store.resetProviders(after: retry.addingTimeInterval(-1), through: retry), [.grokBot])
    }

    @MainActor
    func testFreshCachedQuotaDefersResetReadUntilRetryAfter() async throws {
        let now = Date()
        let reset = now.addingTimeInterval(30)
        let retry = now.addingTimeInterval(600)
        var cached = snapshot(.cursor, fetchedAt: now)
        cached.windows[0].resetsAt = reset
        let client = Scripted(provider: .cursor, results: [.success(cached), .failure(.rateLimited(until: retry))])
        let store = try makeStore([client], enabled: [.cursor])
        await store.refresh(force: true)
        await store.refresh(force: true)
        guard case .live = store.statuses[.cursor] else { return XCTFail("Recent quota should remain visible during cooldown") }
        XCTAssertFalse(store.resetProviders(after: now, through: reset).contains(.cursor))
        XCTAssertEqual(store.resetProviders(after: retry.addingTimeInterval(-1), through: retry.addingTimeInterval(1)), [.cursor])
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testPopoverReusesRecentTargetedChecksUntilTheyAgeOut() async throws {
        let now = Date()
        var clock = now.addingTimeInterval(-60)
        let cursor = Scripted(provider: .cursor, results: [.success(snapshot(.cursor, fetchedAt: clock)), .success(snapshot(.cursor, fetchedAt: now))])
        let codex = Scripted(provider: .openai, results: [.success(snapshot(.openai, fetchedAt: clock)), .success(snapshot(.openai, fetchedAt: now))])
        let devin = Scripted(provider: .devin, results: [.success(snapshot(.devin, fetchedAt: clock)), .success(snapshot(.devin, fetchedAt: now))])
        let store = try makeStore([cursor, codex, devin], enabled: [.cursor, .openai, .devin])
        store.checkClock = { clock }
        store.retryClock = { clock }
        await store.refresh(force: true)
        clock = now
        await store.refresh(force: true, providers: [.cursor, .openai])
        XCTAssertEqual([cursor.calls, codex.calls, devin.calls], [2, 2, 1])

        clock = now.addingTimeInterval(1)
        await store.refreshIfStale()
        XCTAssertEqual([cursor.calls, codex.calls, devin.calls], [2, 2, 2])
        clock = now.addingTimeInterval(45)
        await store.refreshIfStale()
        XCTAssertEqual([cursor.calls, codex.calls, devin.calls], [3, 3, 2])
    }

    @MainActor
    func testPopoverJoinsTargetedCheckWhileRefreshingOtherProviders() async throws {
        network()
        let gate = TestGate()
        let cursor = ReachingClient(provider: .cursor, reading: snapshot(.cursor), secondCallGate: gate)
        let devin = Scripted(provider: .devin, results: [.success(snapshot(.devin))])
        let store = try makeStore([cursor, devin], enabled: [.cursor, .devin])
        defer { gate.open(); store.stop() }
        let now = Date()
        store.checkClock = { now.addingTimeInterval(-60) }
        store.retryClock = store.checkClock
        await store.refresh(force: true)
        store.checkClock = { now }
        store.retryClock = store.checkClock
        let live = Task { await store.refresh(force: true, providers: [.cursor]) }
        await waitUntil { cursor.calls == 2 }
        XCTAssertEqual(cursor.calls, 2)
        let popover = Task { await store.refreshIfStale() }
        await waitUntil { devin.calls == 2 }
        XCTAssertEqual(devin.calls, 2)
        gate.open()
        await live.value
        await popover.value
        XCTAssertEqual([cursor.calls, devin.calls], [2, 2])
    }

    @MainActor
    func testPopoverRetriesFailedTargetedCheckEvenWithRecentCachedUsage() async throws {
        let cursor = Scripted(provider: .cursor, results: [.success(snapshot(.cursor)), .failure(.unreachable), .success(snapshot(.cursor, used: 60))])
        let store = try makeStore([cursor], enabled: [.cursor])
        await store.refresh(force: true, providers: [.cursor])
        await store.refresh(force: true, providers: [.cursor])
        await store.refreshIfStale()
        XCTAssertEqual(cursor.calls, 3)
        XCTAssertEqual(store.statuses[.cursor]?.snapshot?.usedPercent, 60)
    }

    @MainActor
    func testPopoverChecksNewProviderAndHonorsRetryAfterWhileReusingCursor() async throws {
        let cursor = Scripted(provider: .cursor, results: [.success(snapshot(.cursor))])
        let codex = Scripted(provider: .openai, results: [.failure(.rateLimited(until: Date().addingTimeInterval(600)))])
        let devin = Scripted(provider: .devin, results: [.success(snapshot(.devin))])
        let store = try makeStore([cursor, codex, devin], enabled: [.cursor, .openai, .devin])
        await store.refresh(force: true, providers: [.cursor, .openai])
        await store.refreshIfStale()
        XCTAssertEqual([cursor.calls, codex.calls, devin.calls], [1, 1, 1])
        await store.refreshNow()
        XCTAssertEqual([cursor.calls, codex.calls, devin.calls], [2, 1, 2])
    }

    @MainActor
    func testPartialPopoverCheckLeavesTimerDueAfterRetryWithoutCachedUsage() async throws {
        let tick = Date()
        var clock = tick.addingTimeInterval(-120)
        let cursor = Scripted(provider: .cursor, results: [
            .failure(.rateLimited(until: tick.addingTimeInterval(-5))), .success(snapshot(.cursor, fetchedAt: tick))
        ])
        let codex = Scripted(provider: .openai, results: [.success(snapshot(.openai, fetchedAt: tick.addingTimeInterval(-60)))])
        let store = try makeStore([cursor, codex], enabled: [.cursor, .openai])
        store.checkClock = { clock }
        store.retryClock = { clock }
        await store.refresh(force: true, providers: [.cursor])
        clock = tick.addingTimeInterval(-60)
        await store.refresh(force: true, providers: [.openai])
        clock = tick.addingTimeInterval(-35)
        await store.refreshIfStale()
        XCTAssertEqual([cursor.calls, codex.calls], [1, 1])
        clock = tick.addingTimeInterval(-10)
        await store.refreshIfStale()
        XCTAssertEqual([cursor.calls, codex.calls], [1, 2])
        XCTAssertNil(store.statuses[.cursor]?.snapshot)

        clock = tick
        await store.refresh()
        XCTAssertEqual(cursor.calls, 2)
        XCTAssertEqual(codex.calls, 2)
        XCTAssertEqual(store.checkedAt[.cursor], tick)
    }

    @MainActor
    func testPopoverWithOnlyFreshTargetedChecksSkipsSavingAndSharing() async throws {
        let cursor = Scripted(provider: .cursor, results: [.success(snapshot(.cursor))])
        let cache = SnapshotCache(directory: try makeFolder())
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor])), clients: [cursor], cache: cache)
        await store.refresh(force: true, providers: [.cursor])
        try FileManager.default.removeItem(at: cache.checkedURL)
        store.sharingClock = { XCTFail("No new readings to share"); return .now }
        await store.refreshIfStale()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.checkedURL.path))
        XCTAssertNil(store.lastAttempt)
        XCTAssertEqual(cursor.calls, 1)
    }

    @MainActor
    func testPopoverDuringRetryAfterLeavesTimerDueWithoutCachedUsage() async throws {
        let tick = Date()
        var clock = tick.addingTimeInterval(-100)
        let failure = try XCTUnwrap(TokenroomHTTP.mapStatus(500, provider: .cursor, now: clock))
        let limited = try XCTUnwrap(TokenroomHTTP.mapStatus(429, retryAfter: "80", provider: .cursor, now: tick.addingTimeInterval(-85)))
        let cursor = Scripted(provider: .cursor, results: [.failure(failure), .failure(limited), .success(snapshot(.cursor, fetchedAt: tick))])
        let store = try makeStore([cursor], enabled: [.cursor])
        store.checkClock = { clock }
        store.retryClock = { clock }
        await store.refreshIfStale()
        clock = tick.addingTimeInterval(-85)
        await store.refreshNow([.cursor])
        for offset in [-65.0, -35, -10] {
            clock = tick.addingTimeInterval(offset)
            await store.refreshIfStale()
            XCTAssertEqual(cursor.calls, 2)
            XCTAssertNil(store.statuses[.cursor]?.snapshot)
        }

        clock = tick
        await store.refresh()
        XCTAssertEqual(cursor.calls, 3)
        XCTAssertEqual(store.checkedAt[.cursor], tick)
    }

    @MainActor
    func testTimerRetriesOnlyProvidersRestingDuringMixedPopoverCheck() async throws {
        let tick = Date()
        var clock = tick.addingTimeInterval(-Provider.claude.minimumInterval - 5)
        let claude = Scripted(provider: .claude, results: [.failure(.unreachable), .success(snapshot(.claude, fetchedAt: tick))])
        let cursor = Scripted(provider: .cursor, results: [.failure(.rateLimited(until: tick.addingTimeInterval(-5))), .success(snapshot(.cursor, fetchedAt: tick))])
        let devin = Scripted(provider: .devin, results: [.success(snapshot(.devin, fetchedAt: tick.addingTimeInterval(-10)))])
        let store = try makeStore([claude, cursor, devin], enabled: [.claude, .cursor, .devin])
        store.checkClock = { clock }
        store.retryClock = { clock }
        await store.refresh(force: true, providers: [.claude, .cursor])
        clock = tick.addingTimeInterval(-10)
        await store.refreshIfStale()
        XCTAssertEqual([claude.calls, cursor.calls, devin.calls], [1, 1, 1])

        clock = tick
        await store.refresh()
        XCTAssertEqual([claude.calls, cursor.calls, devin.calls], [2, 2, 1])
    }

    @MainActor
    func testAProviderTurnedOnIsCheckedAtOnce() async throws {
        let cursor = Scripted(provider: .cursor, results: [.success(snapshot(.cursor))])
        let devin = Scripted(provider: .devin, results: [.success(snapshot(.devin, used: 12))])
        let store = try makeStore([cursor, devin], enabled: [.cursor])
        await store.refresh(force: true)
        XCTAssertEqual(devin.calls, 0)
        store.setEnabled(.devin, true)
        XCTAssertTrue(store.settings.isEnabled(.devin))
        await waitUntil { devin.calls == 1 }
        XCTAssertEqual(devin.calls, 1)
        await waitUntil { store.statuses[.devin]?.snapshot != nil }
        guard case .live(let reading) = store.statuses[.devin] else {
            return XCTFail("Expected a reading, got \(String(describing: store.statuses[.devin]))")
        }
        XCTAssertEqual(reading.usedPercent, 12)
        XCTAssertEqual(cursor.calls, 1, "Only the provider turned on")
    }

    @MainActor
    func testTurningAProviderBackOnKeepsItsSpacingAndRetryAfter() async throws {
        let claude = Scripted(provider: .claude, results: [.success(snapshot(.claude))])
        let cursor = Scripted(provider: .cursor, results: [.failure(.rateLimited(until: Date().addingTimeInterval(600)))])
        let store = try makeStore([claude, cursor], enabled: [.claude, .cursor])
        await store.refresh(force: true)
        XCTAssertEqual([claude.calls, cursor.calls], [1, 1])
        for provider in [Provider.claude, .cursor] {
            await store.setEnabled(provider, false)?.value
            await store.setEnabled(provider, true)?.value
        }
        XCTAssertEqual(claude.calls, 1, "Checked a moment ago: its five minutes hold")
        XCTAssertEqual(cursor.calls, 1, "No call before its Retry-After")
        guard case .rateLimited = store.statuses[.cursor] else {
            return XCTFail("Expected the rate limit kept, got \(String(describing: store.statuses[.cursor]))")
        }
    }

    @MainActor
    func testAProviderTurnedOffLeavesTheiPhonesListAtOnce() async throws {
        let cloud = StandInCloud()
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults(enabled: [.cursor, .devin])),
            clients: [Scripted(provider: .cursor, results: [.success(snapshot(.cursor))]),
                      Scripted(provider: .devin, results: [.success(snapshot(.devin))])],
            cache: SnapshotCache(directory: try makeFolder()),
            relay: RelayPublisher(defaults: makeDefaults(enabled: []), cloud: cloud, iCloudBudget: 5)
        )
        await store.refresh(force: true)
        XCTAssertEqual(cloud.envelopes.map { $0.providers.map(\.id) }, [["cursor", "devin"]])
        store.setEnabled(.devin, false)
        await waitUntil { cloud.envelopes.count == 2 }
        XCTAssertEqual(cloud.envelopes.last?.providers.map(\.id), ["cursor"])
    }

    @MainActor
    func testANewRefreshIntervalStartsTheWaitOver() async throws {
        let store = try makeStore([Scripted(provider: .cursor, results: [.success(snapshot(.cursor))])], enabled: [.cursor])
        XCTAssertEqual(store.settings.refreshMinutes, 10)
        store.start()
        defer { store.stop() }
        await waitUntil { store.nextTimedCheck != nil }
        XCTAssertEqual(try XCTUnwrap(store.nextTimedCheck).timeIntervalSinceNow, 600, accuracy: 30)

        store.setRefreshMinutes(30)
        XCTAssertEqual(store.settings.refreshMinutes, 30)
        await waitUntil { (store.nextTimedCheck?.timeIntervalSinceNow ?? 0) > 1200 }
        XCTAssertEqual(try XCTUnwrap(store.nextTimedCheck).timeIntervalSinceNow, 1800, accuracy: 30)

        store.setRefreshMinutes(5)
        await waitUntil { (store.nextTimedCheck?.timeIntervalSinceNow ?? .infinity) < 400 }
        XCTAssertEqual(try XCTUnwrap(store.nextTimedCheck).timeIntervalSinceNow, 300, accuracy: 30)
    }

    @MainActor
    func testADeferredReadingIsSharedWithoutAnotherProviderCheck() async throws {
        let now = Date()
        var clock = now
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(enabled: []), cloud: cloud)
        let earlier = snapshot(.cursor, used: 30, fetchedAt: now.addingTimeInterval(-300))
        await publisher.publish(RelayEnvelope(producer: "mac", appVersion: "test", checkedAt: earlier.fetchedAt,
            providers: [RelayProvider(provider: .cursor, status: .live(earlier), checkedAt: earlier.fetchedAt)]),
            now: now.addingTimeInterval(-RelayPublishPolicy.minimumInterval + 2))
        let latest = snapshot(.cursor, used: 40, fetchedAt: now)
        let client = Scripted(provider: .cursor, results: [.success(latest)])
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor])), clients: [client],
            cache: SnapshotCache(directory: try makeFolder()), relay: publisher)
        let gate = TestGate()
        store.sharingClock = { clock }
        store.waitBeforeSharing = { _ in await gate.wait() }
        defer { store.stop(); gate.open() }
        await store.refresh(force: true)
        XCTAssertEqual(cloud.envelopes.count, 1, "The five-minute send spacing still applies")
        clock = now.addingTimeInterval(3)
        gate.open()
        await waitUntil(timeout: 5) { cloud.envelopes.count == 2 }
        XCTAssertEqual(cloud.envelopes.count, 2, "The retained reading must go out when the spacing ends")
        XCTAssertEqual(client.calls, 1, "Delivery must not make another provider request")
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.checkedAt, latest.fetchedAt)
    }

    @MainActor
    func testDeferredDeliveryCoalescesTheLatestReading() async throws {
        let start = Date()
        var clock = start
        let cloud = StandInCloud()
        let publisher = RelayPublisher(defaults: makeDefaults(enabled: []), cloud: cloud)
        let client = Scripted(provider: .cursor, results: [
            .success(snapshot(.cursor, used: 30, fetchedAt: start)),
            .success(snapshot(.cursor, used: 40, fetchedAt: start.addingTimeInterval(60))),
            .success(snapshot(.cursor, used: 50, fetchedAt: start.addingTimeInterval(120)))
        ])
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor])), clients: [client],
            cache: SnapshotCache(directory: try makeFolder()), relay: publisher)
        let gate = TestGate()
        store.sharingClock = { clock }
        store.waitBeforeSharing = { _ in await gate.wait() }
        defer { store.stop(); gate.open() }
        await store.refresh(force: true)
        clock = start.addingTimeInterval(60)
        await store.refresh(force: true)
        clock = start.addingTimeInterval(120)
        await store.refresh(force: true)
        XCTAssertEqual(cloud.envelopes.count, 1)
        clock = start.addingTimeInterval(300)
        gate.open()
        await waitUntil { cloud.envelopes.count == 2 }
        XCTAssertEqual(cloud.envelopes.count, 2)
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.primaryWindow?.used, 50)
        XCTAssertEqual(cloud.envelopes.last?.providers.first?.checkedAt, start.addingTimeInterval(120))
        XCTAssertEqual(client.calls, 3)
        XCTAssertNil(publisher.nextPublishDate(store.relayEnvelope(at: clock), now: clock))
    }

    @MainActor
    func testDeferredDeliveryStopsAtSleepOrStop() async throws {
        for sleeping in [true, false] {
            let start = Date()
            var clock = start
            let cloud = StandInCloud()
            let publisher = RelayPublisher(defaults: makeDefaults(enabled: []), cloud: cloud)
            let client = Scripted(provider: .cursor, results: [
                .success(snapshot(.cursor, used: 30, fetchedAt: start)),
                .success(snapshot(.cursor, used: 40, fetchedAt: start.addingTimeInterval(60)))
            ])
            let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor])), clients: [client],
                cache: SnapshotCache(directory: try makeFolder()), relay: publisher)
            let gate = TestGate()
            store.sharingClock = { clock }
            store.waitBeforeSharing = { _ in await gate.wait() }
            defer { store.stop(); gate.open() }
            await store.refresh(force: true)
            clock = start.addingTimeInterval(60)
            await store.refresh(force: true)
            if sleeping { store.willSleep() } else { store.stop() }
            clock = start.addingTimeInterval(300)
            gate.open()
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(cloud.envelopes.count, 1)
            XCTAssertEqual(client.calls, 2)
        }
    }

    @MainActor
    func testAFailedRelaySendRetriesWithoutAnotherCollection() async throws {
        let start = Date()
        var clock = start
        let cloud = StandInCloud()
        cloud.publishFailure = CKError(.networkFailure)
        let publisher = RelayPublisher(defaults: makeDefaults(enabled: []), cloud: cloud)
        let client = Scripted(provider: .cursor, results: [.success(snapshot(.cursor, fetchedAt: start))])
        let store = QuotaStore(settings: AppSettings(defaults: makeDefaults(enabled: [.cursor])), clients: [client],
            cache: SnapshotCache(directory: try makeFolder()), relay: publisher)
        let gate = TestGate()
        store.sharingClock = { clock }
        store.waitBeforeSharing = { _ in await gate.wait() }
        defer { store.stop(); gate.open() }
        await store.refresh(force: true)
        XCTAssertEqual(cloud.publishStarts, 1)
        XCTAssertTrue(cloud.envelopes.isEmpty)
        cloud.publishFailure = nil
        clock = start.addingTimeInterval(301)
        gate.open()
        await waitUntil { cloud.envelopes.count == 1 }
        XCTAssertEqual(cloud.envelopes.count, 1)
        XCTAssertEqual(cloud.publishStarts, 2)
        XCTAssertEqual(client.calls, 1)
        XCTAssertEqual(cloud.envelopes.first?.providers.first?.checkedAt, start)
    }

    @MainActor
    func testACheckThatCouldntReachTheNetworkIsTriedOnceMore() async throws {
        network(failure: .notConnectedToInternet)
        let cursor = ReachingClient(provider: .cursor, reading: snapshot(.cursor))
        let devin = ReachingClient(provider: .devin, reading: snapshot(.devin))
        let store = try makeStore([cursor, devin], enabled: [.cursor, .devin])
        let gate = TestGate()
        store.waitBeforeOfflineRetry = { await gate.wait() }
        defer { gate.open(); store.stop() }
        await store.refresh(force: true)
        let retry = try XCTUnwrap(store.offlineRetry)
        network(status: 200)
        gate.open()
        await retry.value
        XCTAssertEqual([cursor.calls, devin.calls], [2, 2])
        guard case .live = store.statuses[.cursor], case .live = store.statuses[.devin] else {
            return XCTFail("Expected readings after the retry, got \(store.statuses)")
        }
        XCTAssertNil(store.offlineRetry)

        network(failure: .cannotFindHost)
        let offline = [ReachingClient(provider: .cursor, reading: snapshot(.cursor)), ReachingClient(provider: .devin, reading: snapshot(.devin))]
        let still = try makeStore(offline, enabled: [.cursor, .devin])
        defer { still.stop() }
        still.waitBeforeOfflineRetry = {}
        await still.refresh(force: true)
        await still.offlineRetry?.value
        XCTAssertEqual(offline.map(\.calls), [2, 2])
        XCTAssertNil(still.offlineRetry, "No second retry")

        let alone = ReachingClient(provider: .cursor, reading: snapshot(.cursor))
        let single = try makeStore([alone], enabled: [.cursor])
        let singleGate = TestGate()
        single.waitBeforeOfflineRetry = { await singleGate.wait() }
        defer { singleGate.open(); single.stop() }
        await single.refresh(force: true)
        let singleRetry = try XCTUnwrap(single.offlineRetry)
        network(status: 200)
        singleGate.open()
        await singleRetry.value
        XCTAssertEqual(alone.calls, 2)
        guard case .live = single.statuses[.cursor] else {
            return XCTFail("Expected the single provider to recover")
        }
        XCTAssertNil(single.offlineRetry)
    }

    @MainActor
    func testASignedOutProviderDoesNotPreventOfflineRecovery() async throws {
        network(failure: .notConnectedToInternet)
        let claude = ReachingClient(provider: .claude, reading: snapshot(.claude))
        let cursor = Scripted(provider: .cursor, results: [.failure(.signedOut(Provider.cursor.signInHint))])
        let store = try makeStore([claude, cursor], enabled: [.claude, .cursor])
        let gate = TestGate()
        store.waitBeforeOfflineRetry = { await gate.wait() }
        defer { gate.open(); store.stop() }

        await store.refresh(force: true)
        let retry = try XCTUnwrap(store.offlineRetry)
        network(status: 200)
        gate.open()
        await retry.value

        XCTAssertEqual(claude.calls, 2, "An offline attempt does not consume Claude's five-minute interval")
        XCTAssertEqual(cursor.calls, 1, "The signed-out provider is not part of the network retry")
        guard case .live = store.statuses[.claude] else {
            return XCTFail("Expected the connected provider to recover")
        }
        XCTAssertNil(store.offlineRetry)
    }

    @MainActor
    func testAWakeRefreshDoesNotJoinACancelledFollowUp() async throws {
        let client = HeldFirstClient(provider: .cursor, reading: snapshot(.cursor))
        let store = try makeStore([client], enabled: [.cursor])
        defer { client.release(); store.stop() }
        let first = Task { await store.refresh(force: true) }
        await waitUntil { client.calls == 1 }
        XCTAssertEqual(client.calls, 1)

        var followUpStarted = false
        let followUp = Task {
            followUpStarted = true
            await store.refresh(force: true)
        }
        await waitUntil { followUpStarted }
        store.willSleep()
        store.didWake()
        await store.refresh(force: true)

        XCTAssertEqual(client.calls, 2, "Waking starts a fresh check after the cancelled follow-up ends")
        guard case .live = store.statuses[.cursor] else {
            return XCTFail("Expected a reading from the wake check")
        }
        await first.value
        await followUp.value
    }

    @MainActor
    func testServerErrorsAndTimeoutsKeepTheSpacingAndArentRetried() async throws {
        for (status, failure) in [(500, nil), (404, nil), (400, nil), (200, URLError.Code.timedOut)] as [(Int, URLError.Code?)] {
            network(status: status, failure: failure)
            let claude = ReachingClient(provider: .claude, reading: snapshot(.claude))
            let cursor = ReachingClient(provider: .cursor, reading: snapshot(.cursor))
            let store = try makeStore([claude, cursor], enabled: [.claude, .cursor])
            let gate = TestGate()
            store.waitBeforeOfflineRetry = { await gate.wait() }
            defer { gate.open(); store.stop() }
            await store.refresh(force: true)
            XCTAssertNil(store.offlineRetry, "\(status) \(String(describing: failure)) isn't offline")
            await store.refresh(force: true)
            XCTAssertEqual(claude.calls, 1, "\(status) \(String(describing: failure)): its server was called, so the spacing holds")
            XCTAssertEqual(cursor.calls, 2)
        }
    }

    @MainActor
    func testProviderGoingOfflineDuringAnotherRetryGetsOneRetryOfItsOwn() async throws {
        network(failure: .notConnectedToInternet)
        let held = TestGate()
        let cursor = ReachingClient(provider: .cursor, reading: snapshot(.cursor), secondCallGate: held)
        let devin = ReachingClient(provider: .devin, reading: snapshot(.devin))
        let store = try makeStore([cursor, devin], enabled: [.cursor, .devin])
        defer { held.open(); store.stop() }
        store.waitBeforeOfflineRetry = {}
        await store.refresh(force: true, providers: [.cursor])
        let first = try XCTUnwrap(store.offlineRetry)
        await waitUntil { cursor.calls == 2 }
        XCTAssertEqual(cursor.calls, 2)
        await store.refresh(force: true, providers: [.devin])
        XCTAssertEqual(devin.calls, 1)
        held.open()
        await first.value
        await store.offlineRetry?.value
        XCTAssertEqual([cursor.calls, devin.calls], [2, 2])
        XCTAssertNil(store.offlineRetry)
    }

    @MainActor
    func testTheOfflineRetryKeepsEachProvidersSpacing() async throws {
        network(status: 200)
        let claude = ReachingClient(provider: .claude, reading: snapshot(.claude))
        let cursor = ReachingClient(provider: .cursor, reading: snapshot(.cursor))
        let devin = ReachingClient(provider: .devin, reading: snapshot(.devin))
        let store = try makeStore([claude, cursor, devin], enabled: [.claude, .cursor, .devin])
        let gate = TestGate()
        store.waitBeforeOfflineRetry = { await gate.wait() }
        defer { gate.open(); store.stop() }
        await store.refresh(force: true)
        XCTAssertEqual(claude.calls, 1)

        network(failure: .networkConnectionLost)
        await store.refresh(force: true)
        let retry = try XCTUnwrap(store.offlineRetry, "Cursor and Devin couldn't reach the network")
        network(status: 200)
        gate.open()
        await retry.value
        XCTAssertEqual([cursor.calls, devin.calls], [3, 3])
        XCTAssertEqual(claude.calls, 1, "Claude, called a moment ago, isn't called by the retry")
    }

    @MainActor
    func testAShareAskedForWhileACancelledRoundEndsStillGoesOut() async throws {
        let cloud = StandInCloud(holdsPublishes: 1)
        defer { cloud.release() }
        let store = QuotaStore(
            settings: AppSettings(defaults: makeDefaults(enabled: [.cursor])),
            clients: [Scripted(provider: .cursor, results: [.success(snapshot(.cursor))])],
            cache: SnapshotCache(directory: try makeFolder()),
            relay: RelayPublisher(defaults: makeDefaults(enabled: []), cloud: cloud, iCloudBudget: 5)
        )
        let first = Task { await store.share() }
        await waitUntil { cloud.publishStarts == 1 }
        store.willSleep()
        store.didWake()
        await store.share()
        XCTAssertEqual(cloud.publishStarts, 2, "The request after sleep sent a round of its own")
        XCTAssertEqual(cloud.envelopes.count, 1)
        await first.value
    }

    @MainActor
    func testARateLimitedProviderWithoutAReadingKeepsItsPlaceInTheMenuBar() async throws {
        let client = Scripted(provider: .cursor, results: [.failure(.rateLimited(until: Date().addingTimeInterval(600)))])
        let store = try makeStore([client], enabled: [.cursor])
        await store.refresh(force: true)
        guard case .rateLimited(_, nil) = store.statuses[.cursor] else {
            return XCTFail("Expected rate limited without a reading, got \(String(describing: store.statuses[.cursor]))")
        }
        XCTAssertEqual(store.connectedProviders, [.cursor])
        let meter = try XCTUnwrap(store.menuMeters.first { $0.provider == .cursor })
        XCTAssertTrue(meter.isPlaceholder)
        XCTAssertEqual(meter.displayValue, "–%")
    }

    @MainActor
    func testOpenRouterSaveUsesValidationOnceAndStillRefreshesOtherProvidersOnWake() async throws {
        network()
        StubURLProtocol.handler = { _ in (200, Data(#"{"data":{"limit":100,"limit_remaining":90}}"#.utf8)) }
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let client = APIKeyClient(provider: .openrouter, keys: keys)
        let other = Scripted(provider: .cursor, results: [.success(snapshot(.cursor))])
        let store = try makeStore([client, other], enabled: [.openrouter, .cursor])
        let credential = APIKeyCredential(key: "placeholder")
        let check = try await APIKeyClient.check(for: .openrouter, key: credential.key, region: nil)
        store.willSleep()
        let saved = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .reading(check.snapshot))
        await store.credentialsChanged(for: .openrouter, validation: saved)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertEqual(other.calls, 1)
        XCTAssertEqual(store.checkedAt[.openrouter], check.snapshot.fetchedAt)
        await store.refreshNow([.openrouter])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    @MainActor
    func testSaveDoesNotReplayValidationOverANewerInFlightReading() async throws {
        network()
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let client = APIKeyClient(provider: .openrouter, keys: keys)
        let credential = APIKeyCredential(key: "placeholder")
        for replacing in [false, true] {
            let store = try makeStore([client], enabled: [.openrouter])
            try keys.save(replacing ? "previous" : credential.key, for: .openrouter)
            let requests = Counter()
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            StubURLProtocol.handler = { _ in
                requests.increment()
                if requests.count == 1 {
                    XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
                } else if replacing {
                    return (200, Data(#"{"data":{"limit":100,"limit_remaining":30}}"#.utf8))
                }
                return (200, Data(#"{"data":{"limit":100,"limit_remaining":40}}"#.utf8))
            }
            let refresh = Task { await store.refreshNow([.openrouter]) }
            await waitUntil { requests.count == 1 }
            XCTAssertEqual(requests.count, 1)
            let validation = try OpenRouterParser.snapshot(from: Data(#"{"data":{"limit":100,"limit_remaining":90}}"#.utf8))
            let saved = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .reading(validation))
            Task { @MainActor in release.signal() }
            await store.credentialsChanged(for: .openrouter, validation: saved)
            await refresh.value
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(store.statuses[.openrouter]?.snapshot?.remainingPercent, replacing ? 30 : 40)
            XCTAssertGreaterThan(try XCTUnwrap(store.checkedAt[.openrouter]), validation.fetchedAt)
        }
    }

    @MainActor
    func testRateLimitedRetestsKeepTheReadingFromTheOriginalKeyValidation() async throws {
        network()
        StubURLProtocol.handler = { _ in (200, Data(#"{"data":{"limit":100,"limit_remaining":90}}"#.utf8)) }
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let client = APIKeyClient(provider: .openrouter, keys: keys)
        let store = try makeStore([client], enabled: [.openrouter])
        let credential = APIKeyCredential(key: "placeholder")
        let check = try await APIKeyClient.check(for: .openrouter, key: credential.key, region: nil)
        let reading = check.snapshot
        let saved = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .reading(reading))
        store.retryClock = { reading.fetchedAt.addingTimeInterval(1) }
        await store.credentialsChanged(for: .openrouter, validation: saved)
        XCTAssertEqual(store.checkedAt[.openrouter], reading.fetchedAt)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)

        for offset in [2.0, 3.0] {
            let now = reading.fetchedAt.addingTimeInterval(offset)
            let wait = RetryWait(until: now.addingTimeInterval(120), recordedAt: now)
            let retry = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .limited(wait))
            store.retryClock = { wait.until.addingTimeInterval(-1) }
            await store.credentialsChanged(for: .openrouter, validation: retry)
            await store.refreshNow([.openrouter])
            XCTAssertEqual(store.statuses[.openrouter], .live(reading))
            XCTAssertEqual(store.checkedAt[.openrouter], reading.fetchedAt)
            XCTAssertEqual(StubURLProtocol.requests.count, 1)
        }
        store.retryClock = { reading.fetchedAt.addingTimeInterval(123) }
        await store.refreshNow([.openrouter])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    @MainActor
    func testRateLimitUsesTheSuccessfulReadRevisionAfterALaterFailedCheck() async throws {
        network()
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let client = APIKeyClient(provider: .openrouter, keys: keys)
        let original = APIKeyCredential(key: "placeholder")
        for current in [original, APIKeyCredential(key: "other-holder"), APIKeyCredential(key: original.key, region: "Global")] {
            let store = try makeStore([client], enabled: [.openrouter])
            let revision = Date.now
            try keys.save(original.key, for: .openrouter, now: revision)
            StubURLProtocol.handler = { _ in (200, Data(#"{"data":{"limit":100,"limit_remaining":40}}"#.utf8)) }
            await store.refreshNow([.openrouter])
            let reading = try XCTUnwrap(store.statuses[.openrouter]?.snapshot)
            if current != original {
                try keys.save(current.key, for: .openrouter, region: current.region, now: revision)
            }
            StubURLProtocol.handler = { _ in (500, Data()) }
            await store.refreshNow([.openrouter])
            let count = StubURLProtocol.requests.count
            let now = Date.now
            let wait = RetryWait(until: now.addingTimeInterval(120), recordedAt: now)
            let saved = try SavedKeyValidation.save(current, for: .openrouter, in: keys, warning: nil, outcome: .limited(wait))
            await store.credentialsChanged(for: .openrouter, validation: saved)
            XCTAssertEqual(store.statuses[.openrouter]?.snapshot, current == original ? reading : nil)
            XCTAssertEqual(store.checkedAt[.openrouter], current == original ? reading.fetchedAt : nil)
            XCTAssertEqual(StubURLProtocol.requests.count, count)
        }
    }

    @MainActor
    func testSaveAnywayKeepsOnlyTheSameKeysNewerLiveReadingAndOriginalWait() async throws {
        network()
        StubURLProtocol.handler = { _ in (200, Data(#"{"data":{"limit":100,"limit_remaining":40}}"#.utf8)) }
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let client = APIKeyClient(provider: .openrouter, keys: keys)
        let credential = APIKeyCredential(key: "placeholder")
        for previous in [credential, APIKeyCredential(key: "other-holder"), APIKeyCredential(key: credential.key, region: "Global")] {
            let store = try makeStore([client], enabled: [.openrouter])
            try keys.save(previous.key, for: .openrouter, region: previous.region)
            let now = Date.now
            let wait = RetryWait(until: now.addingTimeInterval(120), recordedAt: now)
            await store.refreshNow([.openrouter])
            let reading = try XCTUnwrap(store.statuses[.openrouter]?.snapshot)
            XCTAssertGreaterThan(reading.fetchedAt, wait.recordedAt)
            let count = StubURLProtocol.requests.count
            let saved = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .limited(wait))
            store.retryClock = { wait.until.addingTimeInterval(-15) }
            await store.credentialsChanged(for: .openrouter, validation: saved)
            if previous == credential {
                XCTAssertEqual(store.statuses[.openrouter], .live(reading))
                XCTAssertEqual(store.checkedAt[.openrouter], reading.fetchedAt)
            } else {
                XCTAssertEqual(store.statuses[.openrouter], .rateLimited(until: wait.until, cached: nil))
                XCTAssertNil(store.checkedAt[.openrouter])
            }
            await store.refreshNow([.openrouter])
            XCTAssertEqual(StubURLProtocol.requests.count, count)
            store.retryClock = { wait.until }
            await store.refreshNow([.openrouter])
            XCTAssertEqual(StubURLProtocol.requests.count, count + 1)
        }
    }

    @MainActor
    func testSaveAnywayHonorsOriginalRetryDateEvenWithLessThanAMinuteLeft() async throws {
        network(status: 429)
        StubURLProtocol.headers = ["Retry-After": "120"]
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let client = APIKeyClient(provider: .openrouter, keys: keys)
        let store = try makeStore([client], enabled: [.openrouter])
        let credential = APIKeyCredential(key: "placeholder")
        let wait: RetryWait
        do {
            _ = try await APIKeyClient.check(for: .openrouter, key: credential.key, region: nil)
            return XCTFail("Expected a rate limit")
        } catch ProviderError.rateLimited(let until) {
            let now = Date.now
            wait = RetryWait(until: ProviderStatus.clampedRetry(until, now: now), recordedAt: now)
        }
        let saved = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .limited(wait))
        store.retryClock = { wait.until.addingTimeInterval(-15) }
        await store.credentialsChanged(for: .openrouter, validation: saved)
        XCTAssertEqual(store.statuses[.openrouter], .rateLimited(until: wait.until, cached: nil))
        await store.refreshNow([.openrouter])
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        store.retryClock = { wait.until }
        StubURLProtocol.handler = { _ in (200, Data(#"{"data":{"limit":100,"limit_remaining":90}}"#.utf8)) }
        await store.refreshNow([.openrouter])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        XCTAssertNotNil(store.statuses[.openrouter]?.snapshot)
    }

    @MainActor
    func testStaleOrReplacedValidationFallsBackToCurrentKey() async throws {
        network()
        StubURLProtocol.handler = { _ in (200, Data(#"{"data":{"limit":100,"limit_remaining":90}}"#.utf8)) }
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let client = APIKeyClient(provider: .openrouter, keys: keys)
        let store = try makeStore([client], enabled: [.openrouter])
        let credential = APIKeyCredential(key: "placeholder")
        let reading = snapshot(.openrouter)
        let replaced = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .reading(reading))
        let revision = try XCTUnwrap(keys.metadata(for: .openrouter)?.addedAt)
        try keys.save("replacement", for: .openrouter, now: revision)
        await store.credentialsChanged(for: .openrouter, validation: replaced)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        try keys.save(credential.key, for: .openrouter, region: "Global", now: revision)
        await store.credentialsChanged(for: .openrouter, validation: replaced)
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        try keys.save(credential.key, for: .openrouter, now: revision.addingTimeInterval(1))
        await store.credentialsChanged(for: .openrouter, validation: replaced)
        XCTAssertEqual(StubURLProtocol.requests.count, 3)
        let stale = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .reading(reading))
        store.retryClock = { reading.fetchedAt.addingTimeInterval(TokenroomHTTP.fetchBudget) }
        await store.credentialsChanged(for: .openrouter, validation: stale)
        XCTAssertEqual(StubURLProtocol.requests.count, 4)
        let past = RetryWait(until: reading.fetchedAt, recordedAt: reading.fetchedAt.addingTimeInterval(-90))
        let expired = try SavedKeyValidation.save(credential, for: .openrouter, in: keys, warning: nil, outcome: .limited(past))
        await store.credentialsChanged(for: .openrouter, validation: expired)
        XCTAssertEqual(StubURLProtocol.requests.count, 5)
    }

    @MainActor
    func testWarningAndFallbackLoginStillRequireNormalCollection() async throws {
        let keys = APIKeyStore(keychain: FakeKeychain().operations, usesDataProtection: false)
        let credential = APIKeyCredential(key: "placeholder")
        let warning = try SavedKeyValidation.save(credential, for: .xaiOrg, in: keys, warning: "Limited access recommended",
                                                   outcome: .reading(snapshot(.xaiOrg)))
        XCTAssertNil(warning)
        XCTAssertNotNil(keys.metadata(for: .xaiOrg)?.warning)
        let login = Scripted(provider: .copilot, results: [.success(snapshot(.copilot, used: 12))])
        let store = try makeStore([login], enabled: [.copilot])
        let saved = try SavedKeyValidation.save(credential, for: .copilot, in: keys, warning: nil, outcome: .reading(snapshot(.copilot)))
        await store.credentialsChanged(for: .copilot, validation: saved)
        XCTAssertEqual(login.calls, 1)
        XCTAssertEqual(store.statuses[.copilot]?.snapshot?.usedPercent, 12)
    }

    @MainActor
    func testABudgetGoesOnTheReadingShownAndNotOnADroppedOne() async throws {
        let old = Date().addingTimeInterval(-2 * 86_400)
        let spend = OrgSpend.snapshot(.openaiOrg, window: OrgSpend.spendWindow(250, now: old), fetchedAt: old)
        let client = Scripted(provider: .openaiOrg, results: [.success(spend), .failure(.expired(Provider.openaiOrg.expiredHint))])
        let store = try makeStore([client], enabled: [.openaiOrg])
        await store.refresh(force: true)
        await store.credentialsChanged(for: .openaiOrg)
        guard case .expired(_, nil) = store.statuses[.openaiOrg] else {
            return XCTFail("Expected an expired session without its two-day-old reading, got \(String(describing: store.statuses[.openaiOrg]))")
        }
        store.settings.setBudget(500, for: .openaiOrg)
        store.budgetDidChange(for: .openaiOrg)
        guard case .expired(_, nil) = store.statuses[.openaiOrg] else {
            return XCTFail("The dropped reading came back: \(String(describing: store.statuses[.openaiOrg]))")
        }

        let folder = try makeFolder()
        let now = Date()
        SnapshotCache(directory: folder).save([.openaiOrg: OrgSpend.snapshot(.openaiOrg, window: OrgSpend.spendWindow(250, now: now), fetchedAt: now)])
        let relaunched = QuotaStore(
            settings: AppSettings(defaults: makeDefaults(enabled: [.openaiOrg])),
            clients: [],
            cache: SnapshotCache(directory: folder)
        )
        guard case .stale = relaunched.statuses[.openaiOrg] else {
            return XCTFail("Expected the saved reading, got \(String(describing: relaunched.statuses[.openaiOrg]))")
        }
        relaunched.settings.setBudget(500, for: .openaiOrg)
        relaunched.budgetDidChange(for: .openaiOrg)
        guard case .stale(let rebudgeted) = relaunched.statuses[.openaiOrg] else {
            return XCTFail("Expected the saved reading, got \(String(describing: relaunched.statuses[.openaiOrg]))")
        }
        XCTAssertEqual(rebudgeted.usedPercent, 50, accuracy: 0.001)
    }
}

final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if isOpen { return true }
                waiting.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let resumed = lock.withLock {
            isOpen = true
            let resumed = waiting
            waiting = []
            return resumed
        }
        resumed.forEach { $0.resume() }
    }
}

final class ReachingClient: ProviderClient, @unchecked Sendable {
    let provider: Provider
    private let reading: QuotaSnapshot
    private let lock = NSLock()
    private var count = 0

    private let secondCallGate: TestGate?

    init(provider: Provider, reading: QuotaSnapshot, secondCallGate: TestGate? = nil) {
        self.secondCallGate = secondCallGate
        self.provider = provider
        self.reading = reading
    }

    var calls: Int {
        lock.withLock { count }
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let call = lock.withLock { count += 1; return count }
        if call == 2 { await secondCallGate?.wait() }
        do {
            _ = try await TokenroomHTTP.get(URL(string: "https://usage.example.invalid/\(provider.rawValue)")!, token: nil, provider: provider)
            return .success(reading)
        } catch let error as ProviderError {
            return .failure(error)
        } catch {
            return .failure(.unreachable)
        }
    }
}

private final class HeldFirstClient: ProviderClient, @unchecked Sendable {
    let provider: Provider
    private let reading: QuotaSnapshot
    private let lock = NSLock()
    private let gate = TestGate()
    private var count = 0

    init(provider: Provider, reading: QuotaSnapshot) {
        self.provider = provider
        self.reading = reading
    }

    var calls: Int { lock.withLock { count } }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        let first = lock.withLock {
            count += 1
            return count == 1
        }
        if first { await gate.wait() }
        return .success(reading)
    }

    func release() { gate.open() }
}

private final class Scripted: ProviderClient, @unchecked Sendable {
    let provider: Provider
    private let lock = NSLock()
    private var results: [Result<QuotaSnapshot, ProviderError>]
    private var count = 0

    init(provider: Provider, results: [Result<QuotaSnapshot, ProviderError>]) {
        self.provider = provider
        self.results = results
    }

    var calls: Int {
        lock.withLock { count }
    }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        lock.withLock {
            count += 1
            return results.count > 1 ? results.removeFirst() : results[0]
        }
    }
}
