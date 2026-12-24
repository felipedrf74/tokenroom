import XCTest
@testable import Tokenroom

final class PhoneCacheAccessTests: XCTestCase {
    private var suites: [String] = []
    private var folders: [URL] = []

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        suites = []
        folders = []
        super.tearDown()
    }

    private func storage() throws -> (defaults: UserDefaults, url: URL) {
        let suite = "tokenroom.tests.phone-cache-access.\(UUID().uuidString)"
        suites.append(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return (defaults, folder.appendingPathComponent(ReadingCache.fileName))
    }

    private func cache(generation: String? = nil) -> ReadingCache {
        let checked = Date(timeIntervalSince1970: 1_790_337_600)
        let provider = RelayProvider(id: "claude", name: "Claude", shortName: "Claude", monogram: "C", tint: "#D97757",
                                     state: "live", checkedAt: checked, primaryWindowID: "weekly",
                                     windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: 42)])
        return ReadingCache(savedAt: checked, isSample: false, items: [.init(provider: provider, source: "Mac")], accountGeneration: generation)
    }

    func testOldFileIsRejectedWhenTheFileCannotBeCleared() throws {
        let storage = try storage()
        let old = cache()
        try old.save(to: storage.url)
        PhoneCacheAccess.invalidate(in: storage.defaults)

        XCTAssertEqual(ReadingCache.load(from: storage.url), old)
        XCTAssertNil(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))
    }

    func testLateWriterCannotReplaceTheNewAccountCache() throws {
        let storage = try storage()
        let oldGeneration = PhoneCacheAccess.generation(in: storage.defaults)
        let oldResult = cache(generation: oldGeneration)
        PhoneCacheAccess.invalidate(in: storage.defaults)
        let newGeneration = try XCTUnwrap(PhoneCacheAccess.generation(in: storage.defaults))
        var current = cache()
        current.savedAt = current.savedAt.addingTimeInterval(60)
        XCTAssertTrue(try PhoneCacheAccess.save(current, at: storage.url, defaults: storage.defaults, generation: newGeneration))
        let before = try Data(contentsOf: storage.url)

        XCTAssertFalse(try PhoneCacheAccess.save(oldResult, at: storage.url, defaults: storage.defaults, generation: oldGeneration))
        XCTAssertEqual(try Data(contentsOf: storage.url), before, "A superseded writer must not replace the current file")
        XCTAssertEqual(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults)?.savedAt, current.savedAt)
    }

    func testSuccessfulWriterStampsAndLoadsTheCurrentGeneration() throws {
        let storage = try storage()
        PhoneCacheAccess.invalidate(in: storage.defaults)
        let generation = try XCTUnwrap(PhoneCacheAccess.generation(in: storage.defaults))
        var result = cache()
        result.localSource = ReadingCache.SourceSnapshot(RelayMerge.Source(
            id: "phone-source", label: "This iPhone",
            envelope: RelayEnvelope(producer: "iphone", appVersion: "", checkedAt: result.savedAt, providers: []),
            kind: .thisPhone
        ))

        XCTAssertTrue(try PhoneCacheAccess.save(result, at: storage.url, defaults: storage.defaults, generation: generation))
        let saved = try XCTUnwrap(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))
        XCTAssertEqual(saved.accountGeneration, generation)
        XCTAssertEqual(saved.localSource?.accountGeneration, generation,
                       "The paired source retains its account fence after merging with a cloud cache")
        XCTAssertEqual(saved.items, result.items)
        XCTAssertEqual(saved.savedAt, result.savedAt)
    }

    func testLegacyNilGenerationIsCompatibleUntilAnAccountChange() throws {
        let storage = try storage()
        let legacy = cache()
        try legacy.save(to: storage.url)

        XCTAssertNil(PhoneCacheAccess.generation(in: storage.defaults))
        XCTAssertEqual(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults), legacy)
        XCTAssertTrue(try PhoneCacheAccess.save(legacy, at: storage.url, defaults: storage.defaults, generation: nil))
        PhoneCacheAccess.invalidate(in: storage.defaults)
        XCTAssertFalse(PhoneCacheAccess.accepts(legacy, defaults: storage.defaults))
        XCTAssertNil(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))
    }

    func testInvalidationRejectsAnAlreadyWrittenResultAndALateDiskWrite() throws {
        let storage = try storage()
        PhoneCacheAccess.invalidate(in: storage.defaults)
        let oldGeneration = try XCTUnwrap(PhoneCacheAccess.generation(in: storage.defaults))
        let old = cache(generation: oldGeneration)
        XCTAssertTrue(try PhoneCacheAccess.save(old, at: storage.url, defaults: storage.defaults, generation: oldGeneration))
        XCTAssertNotNil(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))

        PhoneCacheAccess.invalidate(in: storage.defaults)
        XCTAssertNil(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))
        try old.save(to: storage.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storage.url.path))
        XCTAssertNil(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))
    }

    func testWidgetCacheHitSkipsFileLockWhenNothingQueuedAndKeepsCredentialCheck() throws {
        let storage = try storage()
        let queueDir = storage.url.deletingLastPathComponent()
        PhoneCacheAccess.invalidate(in: storage.defaults)
        let generation = try XCTUnwrap(PhoneCacheAccess.generation(in: storage.defaults))
        let now = Date(timeIntervalSince1970: 1_790_337_600)
        let macItem = cache(generation: generation).items[0]
        let phoneProvider = RelayProvider(
            id: "openai", name: "Codex", shortName: "Codex", monogram: "O", tint: "#10A37F",
            state: "live", checkedAt: now, primaryWindowID: "weekly",
            windows: [.init(id: "weekly", kind: "weekly", title: "Weekly", used: 30)]
        )
        let phoneItem = ReadingCache.Item(provider: phoneProvider, source: "This iPhone", origin: .thisPhone, sourceID: "phone-1")
        let initial = ReadingCache(
            savedAt: now, isSample: false, items: [macItem, phoneItem],
            accountGeneration: generation, cloudReadAt: now
        )
        XCTAssertTrue(try PhoneCacheAccess.save(initial, at: storage.url, defaults: storage.defaults, generation: generation))
        let cached = try XCTUnwrap(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))
        let retry = HistoryQueueRetry()
        XCTAssertFalse(retry.hasPending)

        var legacyLockAttempts = 0
        let legacyOutcome = try PhoneCacheAccess.withCurrentCredentials(
            PhoneCredentials(revisions: cached.credentialRevisions ?? [:]),
            at: storage.url,
            onLockAttempt: { legacyLockAttempts += 1 }
        ) {
            retry.queue([], in: queueDir, generation: generation, now: now, revisions: cached.credentialRevisions ?? [:])
        }
        XCTAssertEqual(legacyLockAttempts, 1)
        XCTAssertEqual(legacyOutcome?.isComplete, true)

        var hitLockAttempts = 0
        let hitWhileLocked = try CacheFileLock.withLock(beside: storage.url) {
            PhoneCacheAccess.resolveWidgetCacheHit(
                cached, at: storage.url, defaults: storage.defaults, retry: retry,
                queueDirectory: queueDir, now: now, onLockAttempt: { hitLockAttempts += 1 }
            )
        }
        XCTAssertEqual(hitLockAttempts, 0)
        XCTAssertEqual(hitWhileLocked.cache, cached)
        XCTAssertNil(hitWhileLocked.retryAt)

        let pendingCreds = try PhoneCredentials().begin([.openai], at: storage.url)
        let duringRotation = PhoneCacheAccess.resolveWidgetCacheHit(
            cached, at: storage.url, defaults: storage.defaults, retry: retry,
            queueDirectory: queueDir, now: now, onLockAttempt: { hitLockAttempts += 1 }
        )
        XCTAssertEqual(hitLockAttempts, 0)
        XCTAssertEqual(duringRotation.retryAt, now)
        XCTAssertEqual(duringRotation.cache?.items.map(\.id), ["claude"])

        let rotated = try pendingCreds.finish([.openai], at: storage.url)
        let afterRotation = PhoneCacheAccess.resolveWidgetCacheHit(
            cached, at: storage.url, defaults: storage.defaults, retry: retry,
            queueDirectory: queueDir, now: now, onLockAttempt: { hitLockAttempts += 1 }
        )
        XCTAssertEqual(hitLockAttempts, 0)
        XCTAssertEqual(afterRotation.retryAt, now)
        XCTAssertEqual(afterRotation.cache?.items.map(\.id), ["claude"])

        var refreshed = cached
        refreshed.credentialRevisions = rotated.revisions
        XCTAssertTrue(try PhoneCacheAccess.save(refreshed, at: storage.url, defaults: storage.defaults, generation: generation))
        let updatedCached = try XCTUnwrap(PhoneCacheAccess.load(at: storage.url, defaults: storage.defaults))

        let snapshot = try QuotaSnapshot.headlined(
            by: [QuotaWindow(id: "weekly", kind: .weekly, title: "Weekly", usedPercent: 35, resetsAt: now.addingTimeInterval(86_400))],
            provider: .openai, fetchedAt: now
        )
        let failedQueue = retry.queue(
            [snapshot], in: queueDir, generation: generation, now: now, revisions: rotated.revisions,
            write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        )
        XCTAssertFalse(failedQueue.isComplete)
        XCTAssertTrue(retry.hasPending)

        let flushed = PhoneCacheAccess.resolveWidgetCacheHit(
            updatedCached, at: storage.url, defaults: storage.defaults, retry: retry,
            queueDirectory: queueDir, now: now, onLockAttempt: { hitLockAttempts += 1 }
        )
        XCTAssertEqual(hitLockAttempts, 1)
        XCTAssertEqual(flushed.cache, updatedCached)
        XCTAssertNil(flushed.retryAt)
        XCTAssertFalse(retry.hasPending)

        PhoneCacheAccess.invalidate(in: storage.defaults)
        let invalidated = PhoneCacheAccess.resolveWidgetCacheHit(
            updatedCached, at: storage.url, defaults: storage.defaults, retry: retry,
            queueDirectory: queueDir, now: now, onLockAttempt: { hitLockAttempts += 1 }
        )
        XCTAssertEqual(hitLockAttempts, 1)
        XCTAssertNil(invalidated.cache)
        XCTAssertEqual(invalidated.retryAt, now)
    }
}
