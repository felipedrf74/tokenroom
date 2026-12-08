import CloudKit
import Synchronization
import XCTest
@testable import Tokenroom

final class RealtimeUsageTests: XCTestCase {
    private var folders: [URL] = []
    private var suites: [String] = []
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
        suites.forEach(TestDefaults.remove)
        suites = []
        super.tearDown()
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    private func makeDefaults() -> UserDefaults {
        let (name, defaults) = TestDefaults.make(owner: "\(Self.self)", index: suites.count)
        suites.append(name)
        return defaults
    }

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    private func asking(until seconds: TimeInterval, from asked: TimeInterval = 0) -> LiveDemand {
        LiveDemand(viewers: ["phone": .init(requestedAt: at(asked), until: at(seconds))])
    }

    func testAMacNoIPhoneEverAskedLooksLessOftenAndIsNeverLaterAfterAFailedLook() {
        var responder = LiveResponder()
        XCTAssertEqual(responder.pollInterval(at: start), LiveResponder.idlePoll, "Told nothing, the cadence is the one it always had")
        XCTAssertEqual(responder.pollInterval(at: start, asked: true, missedAfter: LiveResponder.idlePoll), LiveResponder.idlePoll,
                       "An iPhone has asked: nothing changes, failed looks or not")
        XCTAssertEqual(responder.pollInterval(at: start, asked: false), LiveResponder.restingPoll, "No iPhone ever asked")

        let afterOneMiss = LiveResponder.restingPoll + responder.pollInterval(at: start, asked: false, missedAfter: LiveResponder.restingPoll)
        XCTAssertEqual(afterOneMiss, 2 * LiveResponder.idlePoll, "A resting Mac whose look failed looks again when the second look always came")
        XCTAssertEqual(responder.pollInterval(at: start, asked: false, missedAfter: LiveResponder.restingRetry), LiveResponder.idlePoll,
                       "and keeps the usual pace while looks keep failing")
        XCTAssertEqual(responder.pollInterval(at: start, asked: false, missedAfter: LiveResponder.idlePoll), LiveResponder.idlePoll,
                       "A short look is never added after a wait that wasn't the long one")
        XCTAssertGreaterThan(LiveResponder.restingRetry, 0)

        _ = responder.observe(asking(until: 150), now: start)
        XCTAssertEqual(responder.pollInterval(at: at(1), asked: false), LiveResponder.livePoll, "Asked now: a live Mac is never slowed")
        XCTAssertEqual(responder.pollInterval(at: at(400), asked: false, missedAfter: LiveResponder.restingPoll), LiveResponder.livePoll,
                       "nor one that was live minutes ago")
    }

    @MainActor
    func testTheMacRemembersThatAnIPhoneAskedAcrossLaunchesAndForgetsItWhenTheAccountChanges() async {
        let defaults = makeDefaults()
        let cloud = DemandCloud()
        let publisher = RelayPublisher(defaults: defaults, cloud: cloud)
        XCTAssertFalse(publisher.demandAsked)

        _ = await publisher.liveDemand(now: start)
        XCTAssertFalse(publisher.demandAsked, "No request record in iCloud: nobody asked")
        XCTAssertNil(defaults.object(forKey: RelayPublisher.Keys.demandAsked), "and nothing is written")

        cloud.demand = asking(until: 150)
        cloud.failure = CKError(.networkUnavailable)
        _ = await publisher.liveDemand(now: at(5))
        XCTAssertFalse(publisher.demandAsked, "A read that failed says nothing about who asked")
        cloud.failure = nil

        cloud.demand = LiveDemand()
        _ = await publisher.liveDemand(now: at(10))
        XCTAssertTrue(publisher.demandAsked, "A record with no viewer left still means an iPhone asked")

        XCTAssertTrue(RelayPublisher(defaults: defaults, cloud: cloud).demandAsked, "Kept across launches")

        publisher.accountChanged()
        XCTAssertFalse(publisher.demandAsked, "Another iCloud account starts with no history")
        XCTAssertNil(defaults.object(forKey: RelayPublisher.Keys.demandAsked))
    }

    @MainActor
    func testTheMacsLoopRestsUntilAnIPhoneAsksAndMakesUpForALookThatFailed() async throws {
        let defaults = makeDefaults()
        let cloud = DemandCloud()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [],
                               cache: SnapshotCache(directory: try makeFolder()), relay: RelayPublisher(defaults: defaults, cloud: cloud))
        let poll = SteppedPoll()
        let waits = Mutex<[TimeInterval]>([])
        store.waitForDemandPoll = { seconds in
            waits.withLock { $0.append(seconds) }
            try await poll.wait(seconds)
        }
        store.startDemandWatch()
        defer { store.stop() }
        func look(_ count: Int) async throws {
            poll.step()
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline, waits.withLock({ $0.count }) < count { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await look(2)
        cloud.failure = CKError(.networkUnavailable)
        try await look(3)
        try await look(4)
        cloud.failure = nil
        try await look(5)
        cloud.demand = LiveDemand()
        try await look(6)
        XCTAssertEqual(waits.withLock { $0 }, [
            LiveResponder.restingPoll, LiveResponder.restingPoll,
            LiveResponder.restingRetry, LiveResponder.idlePoll,
            LiveResponder.restingPoll,
            LiveResponder.idlePoll,
        ], "Nobody ever asked: resting. A failed read: soon again, then the usual pace. Read again: resting. A request record appears: the usual pace")
    }

    @MainActor
    func testAnAccountChangeBetweenLooksNeverBringsTheNextOneSooner() async throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: RelayPublisher.Keys.demandAsked)
        let cloud = DemandCloud()
        let store = QuotaStore(settings: AppSettings(defaults: defaults), clients: [],
                               cache: SnapshotCache(directory: try makeFolder()), relay: RelayPublisher(defaults: defaults, cloud: cloud))
        let poll = SteppedPoll()
        let waits = Mutex<[TimeInterval]>([])
        store.waitForDemandPoll = { seconds in
            waits.withLock { $0.append(seconds) }
            try await poll.wait(seconds)
        }
        store.startDemandWatch()
        defer { store.stop() }
        var deadline = Date().addingTimeInterval(5)
        while Date() < deadline, waits.withLock({ $0.count }) < 1 { try await Task.sleep(for: .milliseconds(5)) }
        cloud.failure = CKError(.notAuthenticated)
        store.accountChanged()
        poll.step()
        deadline = Date().addingTimeInterval(5)
        while Date() < deadline, waits.withLock({ $0.count }) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(waits.withLock { $0 }.prefix(2), [LiveResponder.idlePoll, LiveResponder.idlePoll],
                       "The wait before the failed look was the usual one, so the next is too")
    }
}
