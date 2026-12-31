import Foundation
import Synchronization
import XCTest
@testable import Tokenroom

@MainActor
final class IndependentRefreshTests: XCTestCase {
    func testTimerAtEndOfSpacingFollowsAnInFlightLocalPopoverRead() async {
        let tick = Date()
        var clock = tick.addingTimeInterval(-Provider.claude.minimumInterval)
        let gate = AsyncTestGate()
        let claude = Client(snapshot(.claude, at: clock), localGate: gate)
        let store = makeStore([claude])
        defer { gate.open(); store.stop() }
        store.checkClock = { clock }
        store.retryClock = { clock }
        await store.refreshNow([.claude])
        clock = tick.addingTimeInterval(-1)
        let opening = Task { await store.refreshIfStale() }
        await expect("The popover did not start its local read") { gate.enteredCount == 1 }
        clock = tick
        var timerStarted = false
        let timer = Task {
            timerStarted = true
            await store.refresh()
        }
        await expect("The timer did not start") { timerStarted }
        XCTAssertEqual(claude.calls, 1)
        gate.open()
        await opening.value
        await timer.value
        XCTAssertEqual(claude.calls, 2)
    }

    func testRestingClaudeAppliesLocalReadingWhileBatchNetworkFetchIsBlocked() async {
        let now = Date()
        let direct = snapshot(.claude, used: 20, at: now.addingTimeInterval(-60))
        let local = snapshot(.claude, used: 35, at: now)
        let localGate = AsyncTestGate()
        let claude = Client(direct, local: local, localGate: localGate)
        let slow = Client(snapshot(.cursor), blocked: true)
        let store = makeStore([claude, slow])
        defer {
            localGate.open()
            slow.gate.open()
            store.stop()
        }

        let seed = refresh(store, providers: [.claude])
        await expect("Claude's direct check did not finish") { seed.finished }
        XCTAssertEqual(store.statuses[.claude], .live(direct))
        XCTAssertEqual(slow.calls, 0)

        let batch = refresh(store)
        await expect("Cursor never entered the batch") { slow.calls == 1 }
        XCTAssertEqual(store.statuses[.claude], .live(direct))
        localGate.open()
        await expect("Claude's local reading waited for Cursor") { store.statuses[.claude] == .live(local) }
        XCTAssertEqual(localGate.enteredCount, 1)
        XCTAssertEqual(store.checkedAt[.claude], local.fetchedAt)
        XCTAssertEqual(claude.calls, 1)
        XCTAssertEqual(slow.active, 1)
        XCTAssertFalse(batch.finished)

        slow.gate.open()
        await expect("Batch did not finish after releasing Cursor") { batch.finished }
        XCTAssertEqual(store.statuses[.cursor], .live(slow.reading))
        XCTAssertEqual(store.statuses[.claude], .live(local))
        XCTAssertEqual(claude.calls, 1)
    }

    func testForcedTargetFinishesWhileUnrelatedTargetIsBlocked() async {
        let slow = Client(snapshot(.cursor), blocked: true)
        let fast = Client(snapshot(.devin))
        let store = makeStore([slow, fast])
        defer {
            slow.gate.open()
            store.stop()
        }

        let first = refresh(store, providers: [.cursor])
        await expect("Cursor never started") { slow.calls == 1 }
        XCTAssertEqual(fast.calls, 0)
        let second = refresh(store, providers: [.devin])
        await expect("Devin's forced refresh waited for Cursor") { second.finished }
        XCTAssertEqual(fast.calls, 1)
        XCTAssertEqual(store.statuses[.devin], .live(fast.reading))
        XCTAssertFalse(first.finished)
        XCTAssertEqual(slow.active, 1)

        slow.gate.open()
        await expect("Targeted checks did not drain") { first.finished && second.finished }
        XCTAssertEqual(store.statuses[.cursor], .live(slow.reading))
        XCTAssertEqual(slow.calls, 1)
        XCTAssertEqual(fast.calls, 1)
    }

    func testOverlappingForcedRequestsNeverFetchTheSameProviderConcurrently() async {
        let client = Client(snapshot(.cursor), blocked: true)
        let store = makeStore([client])
        defer {
            client.gate.open()
            store.stop()
        }

        let first = refresh(store, providers: [.cursor])
        await expect("Cursor never started") { client.calls == 1 }
        let others = (0..<3).map { _ in refresh(store, providers: [.cursor]) }
        await expect("Overlapping requests never started") { others.allSatisfy { $0.started } }
        XCTAssertFalse(first.finished)
        XCTAssertEqual(client.active, 1)
        XCTAssertEqual(client.calls, 1)

        client.gate.open()
        await expect("Overlapping requests did not drain") { first.finished && others.allSatisfy { $0.finished } }
        XCTAssertEqual(client.peak, 1)
        XCTAssertLessThanOrEqual(client.calls, 2, "At most one coalesced follow-up")
        XCTAssertEqual(store.statuses[.cursor], .live(client.reading))
    }

    private func makeStore(_ clients: [Client]) -> QuotaStore {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: 0)
        defaults.set(clients.map(\.provider.rawValue), forKey: "enabledProviders")
        defaults.set(Provider.allCases.map(\.rawValue), forKey: "knownProviders")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock {
            TestDefaults.remove(name)
            try? FileManager.default.removeItem(at: folder)
        }
        return QuotaStore(settings: AppSettings(defaults: defaults), clients: clients, cache: SnapshotCache(directory: folder))
    }

    private func snapshot(_ provider: Provider, used: Double = 25, at date: Date = .now) -> QuotaSnapshot {
        let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)
        return QuotaSnapshot(provider: provider, usedPercent: used, resetsAt: nil, fetchedAt: date,
                             primaryTitle: window.title, windows: [window])
    }

    @MainActor
    private final class Request {
        var started = false
        var finished = false
    }

    private func refresh(_ store: QuotaStore, providers: [Provider]? = nil) -> Request {
        let request = Request()
        let task = Task {
            request.started = true
            await store.refresh(force: true, providers: providers)
            request.finished = true
        }
        addTeardownBlock { task.cancel() }
        return request
    }

    private func expect(_ message: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard !Task.isCancelled, ContinuousClock.now < deadline else {
                return XCTFail(message, file: file, line: line)
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private final class Client: ProviderClient {
        let reading: QuotaSnapshot
        let local: QuotaSnapshot?
        let localGate: AsyncTestGate?
        let gate = AsyncTestGate()
        private let counts = Mutex((active: 0, peak: 0))

        init(_ reading: QuotaSnapshot, local: QuotaSnapshot? = nil, localGate: AsyncTestGate? = nil, blocked: Bool = false) {
            self.reading = reading
            self.local = local
            self.localGate = localGate
            if !blocked { gate.open() }
        }

        var provider: Provider { reading.provider }
        var calls: Int { gate.enteredCount }
        var active: Int { counts.withLock { $0.active } }
        var peak: Int { counts.withLock { $0.peak } }

        func fetch() async -> Result<QuotaSnapshot, ProviderError> {
            counts.withLock {
                $0.active += 1
                $0.peak = max($0.peak, $0.active)
            }
            defer { counts.withLock { $0.active -= 1 } }
            do {
                try await gate.waitCancellable()
                return .success(reading)
            } catch {
                return .failure(.unreachable)
            }
        }

        func fetchBetweenCalls(previous: QuotaSnapshot?) async -> QuotaSnapshot? {
            await localGate?.wait()
            return previous == reading ? local : nil
        }
    }
}
