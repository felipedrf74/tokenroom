import XCTest
@testable import Tokenroom

final class PhoneHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_002_800)
    private let weekly = RelayHistory.key(provider: Provider.openai.id, window: "weekly")
    private let sibling = RelayHistory.key(provider: Provider.grok.id, window: "weekly")

    @MainActor
    func testRotationSeparatesRecentSamplesWeeksPendingAndPublishedHistory() throws {
        let folder = try makeFolder()
        let history = PhoneHistory(directory: folder)
        for offset in 1...3 {
            history.record(reading(.openai, 80 + Double(offset), secondsAgo: 60 - Double(offset)), now: now)
            history.record(reading(.grok, 40 + Double(offset), secondsAgo: 60 - Double(offset)), now: now)
        }
        XCTAssertTrue(history.saveIfNeeded())
        XCTAssertEqual(history.samples(provider: .openai, window: "weekly").map(\.used), [81, 82, 83])
        HistoryStore.queue([reading(.openai, 95), reading(.grok, 50)], in: folder, now: now)

        let revisions = [Provider.openai.id: UUID()]
        history.use(revisions)
        XCTAssertTrue(history.samples(provider: .openai, window: "weekly").isEmpty)
        XCTAssertEqual(history.samples(provider: .grok, window: "weekly").map(\.used), [41, 42, 43])
        let preview = PhoneHistory.loadWithPending(from: folder, now: now, revisions: revisions)
        XCTAssertNil(preview[weekly])
        XCTAssertEqual(preview[sibling]?.points.map(\.used), [43, 50])

        history.takePending(now: now)
        XCTAssertEqual(history.weeks, preview)
        XCTAssertTrue(history.relayHistory(for: [.openai]).series.isEmpty)
        XCTAssertTrue(history.samples(provider: .openai, window: "weekly").isEmpty)
        history.record(reading(.openai, 5), now: now)
        XCTAssertTrue(history.saveIfNeeded())
        let restored = PhoneHistory(directory: folder)
        restored.use(revisions)
        XCTAssertEqual(restored.samples(provider: .openai, window: "weekly").map(\.used), [5])
        XCTAssertEqual(restored.relayHistory(for: [.openai]).series.keys.sorted(), [weekly])
        XCTAssertEqual(restored.relayHistory(for: [.openai, .grok]).series, history.weeks)
        XCTAssertEqual(HistoryStore.load(from: folder)[weekly]?.points.first?.used, 83)
    }

    @MainActor
    func testReplacedWidgetQueueCannotReachNewRevisionOrAnotherProvider() throws {
        let folder = try makeFolder()
        let old = [Provider.openai.id: UUID(), Provider.grok.id: UUID()]
        var current = old
        current[Provider.openai.id] = UUID()
        let generation = UUID().uuidString
        XCTAssertTrue(PhoneHistory.queue([reading(.openai, 88), reading(.grok, 42)], in: folder,
                                         generation: generation, now: now, revisions: old).isComplete)
        XCTAssertTrue(HistoryStore.pending(in: folder).isEmpty)
        let history = PhoneHistory(directory: folder)
        history.use(old)
        history.use(current)
        history.takePending(now: now)
        XCTAssertNil(history.weeks[weekly])
        XCTAssertEqual(history.weeks[sibling]?.points.map(\.used), [42])
        XCTAssertTrue(PhoneHistory.queue([reading(.openai, 4)], in: folder, generation: generation,
                                         now: now, revisions: current).isComplete)
        let widgets = PhoneHistory.loadWithPending(from: folder, now: now, revisions: current)
        XCTAssertEqual(widgets[weekly]?.points.map(\.used), [4])
        XCTAssertEqual(widgets[sibling]?.points.map(\.used), [42])
        history.takePending(now: now)
        XCTAssertEqual(history.weeks, widgets)
        let revision = try XCTUnwrap(old[Provider.openai.id])
        let prior = try XCTUnwrap(PhoneHistory.cache(for: .openai, revision: revision, in: folder))
        XCTAssertEqual(HistoryStore.pending(in: prior), [reading(.openai, 88)])
    }

    func testCacheHitRetriesOnlyMatchingProviderRevisions() throws {
        let folder = try makeFolder()
        let retry = HistoryQueueRetry()
        let old = [Provider.openai.id: UUID(), Provider.grok.id: UUID()]
        var current = old
        current[Provider.openai.id] = UUID()
        let failed = retry.queue([reading(.openai, 88), reading(.grok, 42), reading(.copilot, 31)],
                                 in: nil, now: now, revisions: old)
        XCTAssertEqual(failed.failures.count, 3)
        let result = retry.queue([], in: folder, now: now, revisions: current)
        XCTAssertTrue(result.isComplete)
        XCTAssertEqual(Set(result.queued.map(\.provider)), [.grok, .copilot])
        XCTAssertEqual(HistoryStore.pending(in: folder).map(\.provider), [.copilot])
        let widgets = PhoneHistory.loadWithPending(from: folder, now: now, revisions: current)
        XCTAssertNil(widgets[weekly])
        XCTAssertEqual(widgets[sibling]?.points.map(\.used), [42])
        XCTAssertTrue(retry.queue([], in: folder, now: now, revisions: old).queued.isEmpty)
    }

    @MainActor
    func testCleanupKeepsActiveAndOnePreviousCacheWithoutTouchingLegacyOrUnknownEntries() throws {
        let folder = try makeFolder()
        let files = FileManager.default
        let history = PhoneHistory(directory: folder)
        history.record(reading(.openai, 60), now: now)
        XCTAssertTrue(history.saveIfNeeded())
        var caches: [URL] = []
        for value in 1...4 {
            let revision = UUID()
            history.use([Provider.openai.id: revision])
            history.record(reading(.openai, Double(value)), now: now)
            XCTAssertTrue(history.saveIfNeeded())
            caches.append(try XCTUnwrap(PhoneHistory.cache(for: .openai, revision: revision, in: folder)))
        }
        let parent = caches[0].deletingLastPathComponent()
        let unknown = parent.appendingPathComponent("other")
        try files.createDirectory(at: unknown, withIntermediateDirectories: false)
        let link = parent.appendingPathComponent(UUID().uuidString)
        try files.createSymbolicLink(at: link, withDestinationURL: unknown)
        let plainFile = parent.appendingPathComponent(UUID().uuidString)
        try Data().write(to: plainFile)
        let foreign = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: foreign, withIntermediateDirectories: false)
        let unrelated = foreign.appendingPathComponent("unrelated")
        try Data().write(to: unrelated)
        history.pruneRetiredCaches()
        XCTAssertEqual(caches.filter { files.fileExists(atPath: $0.path) }, Array(caches.suffix(2)))
        XCTAssertTrue(files.fileExists(atPath: unknown.path))
        XCTAssertNoThrow(try files.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertTrue(files.fileExists(atPath: plainFile.path))
        XCTAssertTrue(files.fileExists(atPath: unrelated.path))
        XCTAssertEqual(HistoryStore.load(from: folder)[weekly]?.points.map(\.used), [60])
    }

    @MainActor
    func testCleanupDoesNotFollowProviderDirectoryLink() throws {
        let folder = try makeFolder()
        let files = FileManager.default
        let revision = UUID()
        let parent = try XCTUnwrap(PhoneHistory.cache(for: .openai, revision: revision, in: folder)).deletingLastPathComponent()
        let target = try makeFolder()
        try files.createDirectory(at: parent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: parent, withDestinationURL: target)
        for _ in 1...3 {
            let other = target.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: other, withIntermediateDirectories: false)
            try Data().write(to: other.appendingPathComponent(HistoryStore.fileName))
        }
        let history = PhoneHistory(directory: folder)
        history.use([Provider.openai.id: revision])
        history.pruneRetiredCaches()
        XCTAssertEqual(try files.contentsOfDirectory(atPath: target.path).count, 3)
    }

    private func reading(_ provider: Provider, _ used: Double, secondsAgo: Double = 0) -> QuotaSnapshot {
        let window = QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: used, resetsAt: nil)
        return QuotaSnapshot(provider: provider, usedPercent: used, fetchedAt: now.addingTimeInterval(-secondsAgo),
                             primaryTitle: "Weekly", windows: [window])
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
