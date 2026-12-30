import XCTest
@testable import Tokenroom

final class PopoverHeaderTests: XCTestCase {
    private var folders: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        suites.forEach(TestDefaults.remove)
        folders = []
        suites = []
        super.tearDown()
    }

    @MainActor
    private func makeStore(clients: [any ProviderClient], enabled: [Provider]) throws -> QuotaStore {
        let (suite, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(suite)
        defaults.set(enabled.map(\.rawValue), forKey: "enabledProviders")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return QuotaStore(settings: AppSettings(defaults: defaults), clients: clients, cache: SnapshotCache(directory: folder))
    }

    private func snapshot(_ provider: Provider, at date: Date) -> QuotaSnapshot {
        QuotaSnapshot(provider: provider, usedPercent: 40, resetsAt: nil, fetchedAt: date, primaryTitle: "Weekly",
                      windows: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 40, resetsAt: nil)])
    }

    @MainActor
    private func header(_ store: QuotaStore) -> String {
        PopoverView(store: store, onSettings: { _ in }).checkedHeaderText
    }

    @MainActor
    func testPopoverWakesAtTheFirstPermittedRetryAfterAnUnreachableCheck() async throws {
        let client = HeaderClient(provider: .copilot, results: [.failure(.unreachable)])
        let store = try makeStore(clients: [client], enabled: [.copilot])
        defer { store.stop() }
        let start = Date(timeIntervalSinceReferenceDate: 123_456.25)
        let deadline = start.addingTimeInterval(Provider.copilot.minimumInterval)
        store.retryClock = { start }
        await store.refresh(force: true)
        let justBefore = deadline.addingTimeInterval(-0.25)
        store.retryClock = { justBefore }
        await store.refresh(force: true, providers: [.copilot])
        XCTAssertEqual(client.calls, 1)
        let popover = PopoverView(store: store, onSettings: { _ in })
        let waiting = popover.providerCard(.copilot, expanded: false, compact: false)
        XCTAssertNil(waiting.retryTitle)
        let displayed = deadline.addingTimeInterval(0.75).formatted(date: .omitted, time: .standard)
        XCTAssertEqual(waiting.stateReason, "Couldn't reach GitHub Copilot. Retry online at \(displayed).")
        XCTAssertEqual(store.nextPresentationDate(after: justBefore), deadline)
        store.retryClock = { deadline }
        let ready = popover.providerCard(.copilot, expanded: false, compact: false)
        XCTAssertEqual(ready.retryTitle, "Try Again")
        XCTAssertEqual(ready.stateReason, "Couldn't reach GitHub Copilot.")
        await store.refresh(force: true, providers: [.copilot])
        XCTAssertEqual(client.calls, 2)
    }

    @MainActor
    func testWaitingOnlyLimitsOnlineRetriesForTheAffectedProvider() async throws {
        let claude = HeaderClient(provider: .claude, results: [.failure(.unreachable)])
        let cursor = HeaderClient(provider: .cursor, results: [.failure(.unreachable)])
        let store = try makeStore(clients: [claude, cursor], enabled: [.claude, .cursor])
        defer { store.stop() }
        let start = Date.now
        store.retryClock = { start }
        await store.refresh(force: true)
        let popover = PopoverView(store: store, onSettings: { _ in })
        let local = popover.providerCard(.claude, expanded: false, compact: false)
        XCTAssertEqual(local.retryTitle, "Check Local")
        XCTAssertEqual(local.retryAt, start.addingTimeInterval(Provider.claude.minimumInterval))
        XCTAssertEqual(popover.providerCard(.cursor, expanded: false, compact: false).retryTitle, "Try Again")
        await store.refresh(force: true)
        XCTAssertEqual(claude.calls, 1)
        XCTAssertEqual(claude.betweenCalls, 1)
        XCTAssertEqual(cursor.calls, 2)
        store.retryClock = { start.addingTimeInterval(-1) }
        XCTAssertEqual(popover.providerCard(.claude, expanded: false, compact: false).retryTitle, "Try Again")
    }

    @MainActor
    func testFailedRefreshLeavesHeaderOnPreviousSuccessfulCheck() async throws {
        let now = Date.now
        let measuredAt = now.addingTimeInterval(-2 * 3_600)
        let client = HeaderClient(provider: .cursor, results: [.success(snapshot(.cursor, at: measuredAt)), .failure(.unreachable)])
        let store = try makeStore(clients: [client], enabled: [.cursor])
        defer { store.stop() }
        await store.refresh(force: true)
        store.ageReadings(at: now)
        let expected = "Checked \(RelativeTime.ago(measuredAt, now: now))"
        XCTAssertEqual(header(store), expected)
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 2, "The failed refresh actually called the mocked provider")
        XCTAssertEqual(store.lastChecked(.cursor), measuredAt)
        XCTAssertEqual(header(store), expected, "Attempt time must not advertise a new successful check")
    }

    @MainActor
    func testFullySkippedRefreshLeavesHeaderOnPreviousSuccessfulCheck() async throws {
        let now = Date.now
        let measuredAt = now.addingTimeInterval(-30 * 60)
        let client = HeaderClient(provider: .claude, results: [.success(snapshot(.claude, at: measuredAt))])
        let store = try makeStore(clients: [client], enabled: [.claude])
        defer { store.stop() }
        await store.refresh(force: true)
        store.ageReadings(at: now)
        let expected = "Checked \(RelativeTime.ago(measuredAt, now: now))"
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1, "Claude's cooldown skipped the endpoint")
        XCTAssertEqual(client.betweenCalls, 1, "The mocked local fallback returned no reading")
        XCTAssertEqual(store.lastChecked(.claude), measuredAt)
        XCTAssertEqual(header(store), expected)
    }

    @MainActor
    func testHeaderUsesOldestEnabledSuccessfulCheckIncludingSnapshotFallback() throws {
        let store = try makeStore(clients: [], enabled: [.claude, .cursor])
        defer { store.stop() }
        let now = Date.now
        let oldestCheck = now.addingTimeInterval(-2 * 3_600)
        store.statuses[.claude] = .live(snapshot(.claude, at: now.addingTimeInterval(-5 * 3_600)))
        store.checkedAt[.claude] = now.addingTimeInterval(-60)
        store.statuses[.cursor] = .stale(snapshot(.cursor, at: oldestCheck))
        store.checkedAt[.grok] = now.addingTimeInterval(-10 * 3_600)
        store.lastAttempt = now
        store.ageReadings(at: now)
        XCTAssertEqual(header(store), "Checked \(RelativeTime.ago(oldestCheck, now: now))",
                       "Use lastChecked, including snapshot fallback; a disabled provider is not presented")
        XCTAssertEqual(store.lastChecked(.claude), now.addingTimeInterval(-60), "Cards retain their individual check times")
        XCTAssertEqual(store.lastChecked(.cursor), oldestCheck)
    }

    @MainActor
    func testASignedOutProvidersOldCheckIsLeftOut() throws {
        let store = try makeStore(clients: [], enabled: [.claude, .cursor, .devin])
        defer { store.stop() }
        let now = Date.now
        store.statuses[.claude] = .live(snapshot(.claude, at: now.addingTimeInterval(-60)))
        store.checkedAt[.claude] = now.addingTimeInterval(-60)
        store.statuses[.cursor] = .signedOut("Sign in to Cursor")
        store.checkedAt[.cursor] = now.addingTimeInterval(-3 * 86_400)
        store.statuses[.devin] = .expired("Session expired", cached: nil)
        store.checkedAt[.devin] = now.addingTimeInterval(-2 * 86_400)
        store.ageReadings(at: now)
        XCTAssertEqual(header(store), "Checked \(RelativeTime.ago(now.addingTimeInterval(-60), now: now))",
                       "Cursor was signed out days ago and shows no reading; its old check isn't the header's")
    }

    @MainActor
    func testClockRollbackDoesNotReplaceSuccessfulCheckWithFailedAttempt() async throws {
        let attemptTime = Date.now
        let measuredAt = attemptTime.addingTimeInterval(2 * 3_600)
        let client = HeaderClient(provider: .cursor, results: [.success(snapshot(.cursor, at: measuredAt)), .failure(.unreachable)])
        let store = try makeStore(clients: [client], enabled: [.cursor])
        defer { store.stop() }
        await store.refresh(force: true)
        store.ageReadings(at: attemptTime.addingTimeInterval(3_600))
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 2)
        XCTAssertEqual(store.lastChecked(.cursor), measuredAt)
        XCTAssertEqual(header(store), "Checked in the future")
        XCTAssertTrue(store.presentationStatus(for: .cursor).isStale)
    }

    @MainActor
    func testSuccessfulCheckAdvancesHeaderEvenWhenValuesAreUnchanged() async throws {
        let now = Date.now
        let first = snapshot(.cursor, at: now.addingTimeInterval(-2 * 3_600))
        let later = snapshot(.cursor, at: now.addingTimeInterval(-60))
        let client = HeaderClient(provider: .cursor, results: [.success(first), .success(later)])
        let store = try makeStore(clients: [client], enabled: [.cursor])
        defer { store.stop() }
        await store.refresh(force: true)
        await store.refresh(force: true)
        store.ageReadings(at: now)
        XCTAssertEqual(client.calls, 2)
        XCTAssertEqual(store.statuses[.cursor]?.snapshot?.fetchedAt, first.fetchedAt, "Equal values retain the earlier measurement")
        XCTAssertEqual(store.lastChecked(.cursor), later.fetchedAt, "The real successful mocked collection advances checkedAt")
        XCTAssertEqual(header(store), "Checked \(RelativeTime.ago(later.fetchedAt, now: now))")
    }

    @MainActor
    func testRefreshingHeaderStillSaysChecking() throws {
        let store = try makeStore(clients: [], enabled: [.cursor])
        defer { store.stop() }
        store.isRefreshing = true
        XCTAssertEqual(header(store), "Checking…")
    }

    @MainActor
    func testTheLastProviderBeingCheckedIsNamedExceptInAnotherProvidersDetail() async throws {
        let now = Date.now
        let gate = AsyncTestGate()
        defer { gate.open() }
        let store = try makeStore(clients: [GatedClient(provider: .antigravity, gate: gate)], enabled: [.cursor, .antigravity])
        defer { store.stop() }
        store.statuses[.cursor] = .live(snapshot(.cursor, at: now.addingTimeInterval(-120)))
        store.checkedAt[.cursor] = now.addingTimeInterval(-120)
        store.ageReadings(at: now)
        let refresh = Task { await store.refresh(force: true) }
        await gate.waitUntilEntered()
        XCTAssertEqual(store.checkingProviders, [.antigravity])
        XCTAssertEqual(header(store), "Checking Antigravity…")
        let detail = PopoverView(store: store, onSettings: { _ in }, expanded: [.cursor])
        XCTAssertTrue(detail.checkedHeaderText.hasPrefix("Checked "), detail.checkedHeaderText)
        gate.open()
        await refresh.value
    }

    @MainActor
    func testADetailSaysCheckingOnlyWhileThatPlanIsChecked() async throws {
        let now = Date.now
        let gate = AsyncTestGate()
        defer { gate.open() }
        let store = try makeStore(clients: [GatedClient(provider: .cursor, gate: gate)], enabled: [.openai, .grok, .cursor])
        defer { store.stop() }
        store.settings.sharedXSource = .grok
        for provider in [Provider.openai, .grok] {
            store.statuses[provider] = .live(snapshot(provider, at: now.addingTimeInterval(-120)))
            store.checkedAt[provider] = now.addingTimeInterval(-120)
        }
        store.ageReadings(at: now)
        let refresh = Task { await store.refresh(force: true) }
        await gate.waitUntilEntered()
        XCTAssertTrue(store.isRefreshing)
        XCTAssertTrue(store.checkingProviders.isEmpty, "Only the hidden alias is checked")
        let detail = PopoverView(store: store, onSettings: { _ in }, expanded: [.openai])
        XCTAssertEqual(detail.checkedHeaderText, "Checked \(RelativeTime.ago(now.addingTimeInterval(-120), now: now))")
        gate.open()
        await refresh.value
    }

    @MainActor
    func testFailedCheckWithoutSuccessfulReadingStillSaysNever() async throws {
        let client = HeaderClient(provider: .cursor, results: [.failure(.unreachable)])
        let store = try makeStore(clients: [client], enabled: [.cursor])
        defer { store.stop() }
        await store.refresh(force: true)
        XCTAssertEqual(client.calls, 1)
        XCTAssertNil(store.lastChecked(.cursor))
        XCTAssertEqual(header(store), "Not checked yet")
    }
}

private final class HeaderClient: ProviderClient, @unchecked Sendable {
    let provider: Provider
    private let lock = NSLock()
    private var results: [Result<QuotaSnapshot, ProviderError>]
    private var fetchCount = 0
    private var fallbackCount = 0

    init(provider: Provider, results: [Result<QuotaSnapshot, ProviderError>]) {
        self.provider = provider
        self.results = results
    }

    var calls: Int { lock.withLock { fetchCount } }
    var betweenCalls: Int { lock.withLock { fallbackCount } }

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        lock.withLock {
            fetchCount += 1
            return results.count > 1 ? results.removeFirst() : results[0]
        }
    }

    func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot? {
        lock.withLock { fallbackCount += 1 }
        return nil
    }
}

private struct GatedClient: ProviderClient {
    let provider: Provider
    let gate: AsyncTestGate

    func fetch() async -> Result<QuotaSnapshot, ProviderError> {
        await gate.wait()
        return .failure(.unreachable)
    }
}
